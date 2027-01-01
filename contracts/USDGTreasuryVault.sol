// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {IUSDG} from "./interfaces/IUSDG.sol";
import {Ownable2StepLite, ReentrancyGuardLite, SafeUSDGLib} from "./SecurityPrimitives.sol";

/// @title USDGTreasuryVault
/// @notice Compliance-aware multi-bucket DAO/startup treasury vault & ERC-4626-style share pool for Paxos USDG.
///         Key properties:
///           1. Inflation-attack resistant share accounting via 1e6 virtual offset (1 full USDG).
///           2. Strict separation between LP share pool (`lpAssets`) and 4 operational treasury buckets
///              (`PAYROLL`, `GRANTS`, `OPS`, `RESERVE`) with per-bucket epoch spend caps.
///           3. Graceful Paxos `freeze` handling: frozen recipients are quarantined into pull-claim buckets
///              instead of reverting batch payouts or diluting/bricking healthy LPs.
///           4. EIP-712 chain-bound & nonce-bound signed batch disbursements + EIP-2612 permit deposits.
contract USDGTreasuryVault is Ownable2StepLite, ReentrancyGuardLite {
    error ZeroAmount();
    error InvalidBucket();
    error InsufficientShares();
    error InsufficientBucketBalance();
    error EpochCapExceeded();
    error ArrayLengthMismatch();
    error EnforcedPause();
    error SignatureExpired();
    error InvalidSignature();
    error NothingToClaim();
    error AccountStillFrozen();
    error CannotRescueCoreAsset();
    error SlippageExceeded();
    error PolicyTimelockRequired();
    error NoPendingPolicy();
    error PolicyTimelockNotElapsed();

    uint8 public constant BUCKET_PAYROLL = 0;
    uint8 public constant BUCKET_GRANTS = 1;
    uint8 public constant BUCKET_OPS = 2;
    uint8 public constant BUCKET_RESERVE = 3;
    uint8 public constant BUCKET_COUNT = 4;

    // 1 USDG virtual offset prevents ERC-4626 first-depositor inflation & donation attacks.
    uint256 public constant VIRTUAL_ASSETS = 1e6;
    uint256 public constant VIRTUAL_SHARES = 1e6;
    // Loosening a finite bucket policy (raising cap, removing cap via 0, or shortening window) requires 24h delay.
    uint256 public constant POLICY_DELAY = 24 hours;

    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant NAME_HASH = keccak256("PulseVault USDG Treasury");
    bytes32 private constant VERSION_HASH = keccak256("1");
    bytes32 public constant DISBURSE_TYPEHASH = keccak256(
        "BatchDisbursement(uint8 bucketId,bytes32 recipientsHash,bytes32 amountsHash,uint256 nonce,uint256 deadline)"
    );

    IUSDG public immutable usdg;
    uint256 private immutable _initialChainId;
    bytes32 private immutable _initialDomainSeparator;

    bool public paused;
    address public policySigner;

    // LP Share Pool (strictly isolated from operational treasury buckets & quarantined balances)
    uint256 public totalShares;
    mapping(address => uint256) public shareBalance;

    // Operational Treasury Buckets
    struct BucketConfig {
        uint256 balance;
        uint256 epochDuration;
        uint256 epochCap; // 0 means unlimited (still bounded by balance)
        uint256 epochStart;
        uint256 epochSpent;
    }

    struct PendingPolicy {
        uint256 epochDuration;
        uint256 epochCap;
        uint64 executeAfter;
        bool exists;
    }

    BucketConfig[4] private _buckets;
    mapping(uint8 => PendingPolicy) private _pendingPolicies;
    uint256 public totalBucketBalances;

    // Paxos-freeze quarantine ledger (isolated so frozen accounts never brick healthy LPs or batches)
    uint256 public totalQuarantined;
    mapping(address => uint256) public quarantined;

    // EIP-712 replay-protection nonces per signer
    mapping(address => uint256) public nonces;

    event Deposited(address indexed caller, address indexed receiver, uint256 assets, uint256 shares);
    event Redeemed(
        address indexed caller,
        address indexed receiver,
        uint256 shares,
        uint256 assets,
        bool quarantinedOnFreeze
    );
    event BucketFunded(uint8 indexed bucketId, address indexed funder, uint256 amount);
    event BucketReallocated(uint8 indexed fromBucket, uint8 indexed toBucket, uint256 amount);
    event BucketPolicyQueued(
        uint8 indexed bucketId, uint256 epochDuration, uint256 epochCap, uint64 executeAfter
    );
    event BucketPolicyCancelled(uint8 indexed bucketId);
    event BucketPolicyUpdated(uint8 indexed bucketId, uint256 epochDuration, uint256 epochCap);
    event Disbursed(uint8 indexed bucketId, address indexed recipient, uint256 amount);
    event PayoutQuarantined(uint8 indexed bucketId, address indexed recipient, uint256 amount);
    event QuarantinedClaimed(address indexed account, uint256 amount);
    event PolicySignerUpdated(address indexed previousSigner, address indexed newSigner);
    event VaultPaused(address indexed account);
    event VaultUnpaused(address indexed account);
    event TokenRescued(address indexed token, address indexed to, uint256 amount);

    modifier whenNotPaused() {
        if (paused) revert EnforcedPause();
        _;
    }

    constructor(address usdgToken, address initialOwner, address initialPolicySigner)
        Ownable2StepLite(initialOwner)
    {
        if (usdgToken == address(0) || initialPolicySigner == address(0)) revert ZeroAddress();
        usdg = IUSDG(usdgToken);
        policySigner = initialPolicySigner;
        _initialChainId = block.chainid;
        _initialDomainSeparator = _computeDomainSeparator();

        // Default 30-day epoch window; caps configured via setBucketPolicy
        for (uint8 i = 0; i < BUCKET_COUNT; i++) {
            _buckets[i].epochDuration = 30 days;
            _buckets[i].epochStart = block.timestamp;
        }
        emit PolicySignerUpdated(address(0), initialPolicySigner);
    }

    function DOMAIN_SEPARATOR() public view returns (bytes32) {
        return block.chainid == _initialChainId
            ? _initialDomainSeparator
            : _computeDomainSeparator();
    }

    function _computeDomainSeparator() private view returns (bytes32) {
        return keccak256(
            abi.encode(EIP712_DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, address(this))
        );
    }

    // --- Accounting & ERC-4626 Views ---

    /// @notice Assets belonging exclusively to the LP share pool (excludes buckets & quarantined payouts).
    function lpAssets() public view returns (uint256) {
        uint256 bal = usdg.balanceOf(address(this));
        uint256 reserved = totalBucketBalances + totalQuarantined;
        return bal > reserved ? bal - reserved : 0;
    }

    function convertToShares(uint256 assets) public view returns (uint256) {
        return (assets * (totalShares + VIRTUAL_SHARES)) / (lpAssets() + VIRTUAL_ASSETS);
    }

    function convertToAssets(uint256 shares) public view returns (uint256) {
        return (shares * (lpAssets() + VIRTUAL_ASSETS)) / (totalShares + VIRTUAL_SHARES);
    }

    function previewDeposit(uint256 assets) external view returns (uint256) {
        return convertToShares(assets);
    }

    function previewRedeem(uint256 shares) external view returns (uint256) {
        return convertToAssets(shares);
    }

    function getBucket(uint8 bucketId) external view returns (BucketConfig memory) {
        if (bucketId >= BUCKET_COUNT) revert InvalidBucket();
        return _buckets[bucketId];
    }

    function getPendingPolicy(uint8 bucketId) external view returns (PendingPolicy memory) {
        if (bucketId >= BUCKET_COUNT) revert InvalidBucket();
        return _pendingPolicies[bucketId];
    }

    function solvencyHealthy() external view returns (bool) {
        return usdg.balanceOf(address(this)) >= totalBucketBalances + totalQuarantined;
    }

    // --- LP Deposits & Redemptions ---

    function deposit(uint256 assets, address receiver, uint256 minShares)
        public
        nonReentrant
        whenNotPaused
        returns (uint256 shares)
    {
        if (assets == 0) revert ZeroAmount();
        if (receiver == address(0)) revert ZeroAddress();

        shares = convertToShares(assets);
        if (shares == 0 || shares < minShares) revert SlippageExceeded();

        // CEI: update share accounting before external token pull to close read-only reentrancy windows.
        totalShares += shares;
        shareBalance[receiver] += shares;
        SafeUSDGLib.safeTransferFrom(address(usdg), msg.sender, address(this), assets);
        emit Deposited(msg.sender, receiver, assets, shares);
    }

    /// @notice Gas-efficient EIP-2612 permit + deposit with frontrun-safe allowance check.
    function depositWithPermit(
        uint256 assets,
        address receiver,
        uint256 minShares,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external whenNotPaused returns (uint256 shares) {
        if (usdg.allowance(msg.sender, address(this)) < assets) {
            try usdg.permit(msg.sender, address(this), assets, deadline, v, r, s) {} catch {
                // Swallow only if a third party frontran the identical permit and allowance is now set.
                if (usdg.allowance(msg.sender, address(this)) < assets) revert InvalidSignature();
            }
        }
        return deposit(assets, receiver, minShares);
    }

    /// @notice Redeems LP shares. If `receiver` (or caller) is Paxos-frozen, assets move cleanly into
    ///         non-transferable `quarantined[receiver]` so healthy LP share price and accounting never break.
    ///         A frozen caller cannot redirect shares to a different (unfrozen) receiver to evade compliance.
    function redeem(uint256 shares, address receiver, uint256 minAssets)
        external
        nonReentrant
        whenNotPaused
        returns (uint256 assets, bool wasQuarantined)
    {
        if (shares == 0) revert ZeroAmount();
        if (receiver == address(0)) revert ZeroAddress();
        uint256 bal = shareBalance[msg.sender];
        if (bal < shares) revert InsufficientShares();

        bool callerFrozen = SafeUSDGLib.isFrozenSafe(address(usdg), msg.sender);
        if (callerFrozen && receiver != msg.sender) revert AccountStillFrozen();

        assets = convertToAssets(shares);
        if (assets == 0 || assets < minAssets) revert SlippageExceeded();

        // CEI: burn shares first
        unchecked {
            shareBalance[msg.sender] = bal - shares;
        }
        totalShares -= shares;

        bool frozen = callerFrozen
            || SafeUSDGLib.isFrozenSafe(address(usdg), receiver)
            || SafeUSDGLib.isPausedSafe(address(usdg));

        if (frozen || !SafeUSDGLib.tryTransfer(address(usdg), receiver, assets)) {
            quarantined[receiver] += assets;
            totalQuarantined += assets;
            wasQuarantined = true;
        }

        emit Redeemed(msg.sender, receiver, shares, assets, wasQuarantined);
    }

    // --- Operational Treasury Buckets & Epoch Policies ---

    function fundBucket(uint8 bucketId, uint256 amount) external nonReentrant whenNotPaused {
        if (bucketId >= BUCKET_COUNT) revert InvalidBucket();
        if (amount == 0) revert ZeroAmount();

        // CEI: increment bucket accounting before external pull so `lpAssets()` never sees a transient spike.
        _buckets[bucketId].balance += amount;
        totalBucketBalances += amount;
        SafeUSDGLib.safeTransferFrom(address(usdg), msg.sender, address(this), amount);
        emit BucketFunded(bucketId, msg.sender, amount);
    }

    function reallocateBucket(uint8 fromBucket, uint8 toBucket, uint256 amount)
        external
        onlyOwner
        whenNotPaused
    {
        if (fromBucket >= BUCKET_COUNT || toBucket >= BUCKET_COUNT || fromBucket == toBucket) {
            revert InvalidBucket();
        }
        if (amount == 0) revert ZeroAmount();
        if (_buckets[fromBucket].balance < amount) revert InsufficientBucketBalance();

        _buckets[fromBucket].balance -= amount;
        _buckets[toBucket].balance += amount;
        emit BucketReallocated(fromBucket, toBucket, amount);
    }

    /// @notice Immediately applies a tightening bucket policy (setting an initial finite cap,
    ///         lowering a finite cap, or lengthening `epochDuration`). Loosening changes (setting
    ///         `epochCap = 0` unlimited, raising a finite cap, or shortening `epochDuration`) must
    ///         go through `queueBucketPolicy` + `POLICY_DELAY` + `executeBucketPolicy`.
    function setBucketPolicy(uint8 bucketId, uint256 epochDuration, uint256 epochCap)
        external
        onlyOwner
    {
        if (bucketId >= BUCKET_COUNT) revert InvalidBucket();
        if (epochDuration == 0) revert ZeroAmount();
        BucketConfig storage b = _buckets[bucketId];
        if (_isPolicyLoosening(b.epochDuration, b.epochCap, epochDuration, epochCap)) {
            revert PolicyTimelockRequired();
        }
        if (_pendingPolicies[bucketId].exists) {
            delete _pendingPolicies[bucketId];
            emit BucketPolicyCancelled(bucketId);
        }
        _applyBucketPolicy(bucketId, epochDuration, epochCap);
    }

    /// @notice Queues any bucket policy update (mandatory for loosening changes) behind `POLICY_DELAY`.
    function queueBucketPolicy(uint8 bucketId, uint256 epochDuration, uint256 epochCap)
        external
        onlyOwner
    {
        if (bucketId >= BUCKET_COUNT) revert InvalidBucket();
        if (epochDuration == 0) revert ZeroAmount();
        uint64 executeAfter = uint64(block.timestamp + POLICY_DELAY);
        _pendingPolicies[bucketId] = PendingPolicy({
            epochDuration: epochDuration,
            epochCap: epochCap,
            executeAfter: executeAfter,
            exists: true
        });
        emit BucketPolicyQueued(bucketId, epochDuration, epochCap, executeAfter);
    }

    function cancelBucketPolicy(uint8 bucketId) external onlyOwner {
        if (bucketId >= BUCKET_COUNT) revert InvalidBucket();
        if (!_pendingPolicies[bucketId].exists) revert NoPendingPolicy();
        delete _pendingPolicies[bucketId];
        emit BucketPolicyCancelled(bucketId);
    }

    function executeBucketPolicy(uint8 bucketId) external onlyOwner {
        if (bucketId >= BUCKET_COUNT) revert InvalidBucket();
        PendingPolicy memory p = _pendingPolicies[bucketId];
        if (!p.exists) revert NoPendingPolicy();
        if (block.timestamp < p.executeAfter) revert PolicyTimelockNotElapsed();
        delete _pendingPolicies[bucketId];
        _applyBucketPolicy(bucketId, p.epochDuration, p.epochCap);
    }

    function _isPolicyLoosening(
        uint256 oldDuration,
        uint256 oldCap,
        uint256 newDuration,
        uint256 newCap
    ) private pure returns (bool) {
        if (oldCap == 0) {
            // Switching from unlimited (0) to any finite cap (> 0) tightens the policy.
            return false;
        }
        return newCap == 0 || newCap > oldCap || newDuration < oldDuration;
    }

    function _applyBucketPolicy(uint8 bucketId, uint256 epochDuration, uint256 epochCap) private {
        BucketConfig storage b = _buckets[bucketId];
        b.epochDuration = epochDuration;
        b.epochCap = epochCap;
        if (block.timestamp >= b.epochStart && block.timestamp - b.epochStart >= epochDuration) {
            b.epochStart = block.timestamp;
            b.epochSpent = 0;
        }
        emit BucketPolicyUpdated(bucketId, epochDuration, epochCap);
    }

    function setPolicySigner(address newSigner) external onlyOwner {
        if (newSigner == address(0)) revert ZeroAddress();
        emit PolicySignerUpdated(policySigner, newSigner);
        policySigner = newSigner;
    }

    /// @notice Batch disbursement governed by owner + epoch cap. Frozen recipients are quarantined individually;
    ///         healthy recipients in the same batch are always paid with zero revert contagion.
    function disburseBatch(
        uint8 bucketId,
        address[] calldata recipients,
        uint256[] calldata amounts
    ) external onlyOwner nonReentrant whenNotPaused {
        _disburseBatchInternal(bucketId, recipients, amounts);
    }

    /// @notice EIP-712 signed batch disbursement authorized off-chain by `policySigner`.
    function executeSignedDisbursement(
        uint8 bucketId,
        address[] calldata recipients,
        uint256[] calldata amounts,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant whenNotPaused {
        if (block.timestamp > deadline) revert SignatureExpired();

        address signer = policySigner;
        uint256 currentNonce = nonces[signer];
        bytes32 structHash = keccak256(
            abi.encode(
                DISBURSE_TYPEHASH,
                bucketId,
                keccak256(abi.encodePacked(recipients)),
                keccak256(abi.encodePacked(amounts)),
                currentNonce,
                deadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));
        address recovered = SafeUSDGLib.recoverCanonical(digest, v, r, s);
        if (recovered == address(0) || recovered != signer) revert InvalidSignature();

        unchecked {
            nonces[signer] = currentNonce + 1;
        }
        _disburseBatchInternal(bucketId, recipients, amounts);
    }

    function _disburseBatchInternal(
        uint8 bucketId,
        address[] calldata recipients,
        uint256[] calldata amounts
    ) private {
        if (bucketId >= BUCKET_COUNT) revert InvalidBucket();
        uint256 len = recipients.length;
        if (len != amounts.length || len == 0) revert ArrayLengthMismatch();

        uint256 total;
        for (uint256 i = 0; i < len; i++) {
            if (recipients[i] == address(0)) revert ZeroAddress();
            if (amounts[i] == 0) revert ZeroAmount();
            total += amounts[i];
        }

        BucketConfig storage b = _buckets[bucketId];
        if (b.balance < total) revert InsufficientBucketBalance();

        if (block.timestamp >= b.epochStart && block.timestamp - b.epochStart >= b.epochDuration) {
            b.epochStart = block.timestamp;
            b.epochSpent = 0;
        }
        if (b.epochCap > 0 && b.epochSpent + total > b.epochCap) {
            revert EpochCapExceeded();
        }

        // Effects first
        b.balance -= total;
        b.epochSpent += total;
        totalBucketBalances -= total;

        bool tokenPaused = SafeUSDGLib.isPausedSafe(address(usdg));

        for (uint256 i = 0; i < len; i++) {
            address to = recipients[i];
            uint256 amt = amounts[i];
            bool frozen = tokenPaused || SafeUSDGLib.isFrozenSafe(address(usdg), to);
            if (frozen || !SafeUSDGLib.tryTransfer(address(usdg), to, amt)) {
                quarantined[to] += amt;
                totalQuarantined += amt;
                emit PayoutQuarantined(bucketId, to, amt);
            } else {
                emit Disbursed(bucketId, to, amt);
            }
        }
    }

    // --- Quarantine Recovery (Once Paxos Unfreezes) ---

    function claimQuarantined(address account) external nonReentrant whenNotPaused {
        uint256 amt = quarantined[account];
        if (amt == 0) revert NothingToClaim();
        if (SafeUSDGLib.isFrozenSafe(address(usdg), account) || SafeUSDGLib.isPausedSafe(address(usdg))) {
            revert AccountStillFrozen();
        }

        quarantined[account] = 0;
        totalQuarantined -= amt;
        SafeUSDGLib.safeTransfer(address(usdg), account, amt);
        emit QuarantinedClaimed(account, amt);
    }

    // --- Safety Controls ---

    function pause() external onlyOwner {
        paused = true;
        emit VaultPaused(msg.sender);
    }

    function unpause() external onlyOwner {
        paused = false;
        emit VaultUnpaused(msg.sender);
    }

    /// @notice Rescues stray third-party tokens. Strictly forbids withdrawing the vault's core USDG asset.
    function rescueToken(address token, address to, uint256 amount) external onlyOwner nonReentrant {
        if (token == address(usdg)) revert CannotRescueCoreAsset();
        if (to == address(0)) revert ZeroAddress();
        SafeUSDGLib.safeTransfer(token, to, amount);
        emit TokenRescued(token, to, amount);
    }
}
