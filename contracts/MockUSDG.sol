// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {IUSDG} from "./interfaces/IUSDG.sol";
import {Ownable2StepLite, SafeUSDGLib} from "./SecurityPrimitives.sol";

/// @title MockUSDG
/// @notice 6-decimal ERC-20 + EIP-2612 Permit + Paxos Global Dollar (USDG) asset-protection mock.
///         For LOCAL TESTING and testnets lacking official USDG ONLY.
///         Canonical Paxos USDG addresses:
///           - Arbitrum One (42161):       0x004B506865409877C9fA29bfb1ebA929984B9bbC
///           - Arbitrum Sepolia (421614):  0xFFC95faa3d63Cde504a05B567C600B78C0b41892
///           - Robinhood Chain (4663):     0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168
///         Docs: https://docs.paxos.com/guides/stablecoin/usdg
contract MockUSDG is IUSDG, Ownable2StepLite {
    error InsufficientBalance();
    error InsufficientAllowance();
    error FrozenAddress(address account);
    error NotFrozen(address account);
    error EnforcedPause();
    error PermitExpired();
    error InvalidSignature();
    error NotAssetProtectionRole();

    string public constant name = "Global Dollar (Test Mock)";
    string public constant symbol = "USDG";
    uint8 public constant decimals = 6;

    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant NAME_HASH = keccak256("Global Dollar (Test Mock)");
    bytes32 private constant VERSION_HASH = keccak256("1");
    bytes32 public constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    uint256 private immutable _initialChainId;
    bytes32 private immutable _initialDomainSeparator;

    uint256 public totalSupply;
    address public assetProtectionRole;
    bool public paused;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => uint256) public nonces;
    mapping(address => bool) public isFrozen;

    event AssetProtectionRoleSet(address indexed previousRole, address indexed newRole);

    constructor(address initialOwner, address initialAssetProtectionRole)
        Ownable2StepLite(initialOwner)
    {
        if (initialAssetProtectionRole == address(0)) revert ZeroAddress();
        assetProtectionRole = initialAssetProtectionRole;
        _initialChainId = block.chainid;
        _initialDomainSeparator = _computeDomainSeparator();
        emit AssetProtectionRoleSet(address(0), initialAssetProtectionRole);
    }

    modifier onlyAssetProtection() {
        if (msg.sender != assetProtectionRole) revert NotAssetProtectionRole();
        _;
    }

    modifier whenNotPaused() {
        if (paused) revert EnforcedPause();
        _;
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

    // --- Compliance / Asset Protection ---

    function setAssetProtectionRole(address newRole) external onlyOwner {
        if (newRole == address(0)) revert ZeroAddress();
        emit AssetProtectionRoleSet(assetProtectionRole, newRole);
        assetProtectionRole = newRole;
    }

    function freeze(address account) external onlyAssetProtection {
        if (account == address(0)) revert ZeroAddress();
        isFrozen[account] = true;
        emit Frozen(account);
    }

    function unfreeze(address account) external onlyAssetProtection {
        isFrozen[account] = false;
        emit Unfrozen(account);
    }

    function wipeFrozenAddress(address account) external onlyAssetProtection {
        if (!isFrozen[account]) revert NotFrozen(account);
        uint256 bal = balanceOf[account];
        balanceOf[account] = 0;
        totalSupply -= bal;
        emit WipedFrozenAddress(account, bal);
        emit Transfer(account, address(0), bal);
    }

    function pause() external onlyOwner {
        paused = true;
        emit Paused(msg.sender);
    }

    function unpause() external onlyOwner {
        paused = false;
        emit Unpaused(msg.sender);
    }

    // --- Mint / Burn (Test Mock) ---

    function mint(address to, uint256 value) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        if (isFrozen[to]) revert FrozenAddress(to);
        totalSupply += value;
        balanceOf[to] += value;
        emit Transfer(address(0), to, value);
    }

    function burn(uint256 value) external whenNotPaused {
        if (isFrozen[msg.sender]) revert FrozenAddress(msg.sender);
        uint256 bal = balanceOf[msg.sender];
        if (bal < value) revert InsufficientBalance();
        unchecked {
            balanceOf[msg.sender] = bal - value;
        }
        totalSupply -= value;
        emit Transfer(msg.sender, address(0), value);
    }

    // --- ERC-20 ---

    function transfer(address to, uint256 value) external whenNotPaused returns (bool) {
        _transfer(msg.sender, to, value);
        return true;
    }

    function approve(address spender, uint256 value) external whenNotPaused returns (bool) {
        if (spender == address(0)) revert ZeroAddress();
        if (isFrozen[msg.sender]) revert FrozenAddress(msg.sender);
        if (isFrozen[spender]) revert FrozenAddress(spender);
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) external whenNotPaused returns (bool) {
        if (isFrozen[msg.sender]) revert FrozenAddress(msg.sender);
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            if (allowed < value) revert InsufficientAllowance();
            unchecked {
                allowance[from][msg.sender] = allowed - value;
            }
        }
        _transfer(from, to, value);
        return true;
    }

    // --- EIP-2612 Permit ---

    function permit(
        address owner_,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external whenNotPaused {
        if (block.timestamp > deadline) revert PermitExpired();
        if (spender == address(0)) revert ZeroAddress();
        if (isFrozen[owner_]) revert FrozenAddress(owner_);
        if (isFrozen[spender]) revert FrozenAddress(spender);

        uint256 currentNonce = nonces[owner_];
        bytes32 structHash =
            keccak256(abi.encode(PERMIT_TYPEHASH, owner_, spender, value, currentNonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR(), structHash));

        address recovered = SafeUSDGLib.recoverCanonical(digest, v, r, s);
        if (recovered == address(0) || recovered != owner_) revert InvalidSignature();

        unchecked {
            nonces[owner_] = currentNonce + 1;
        }
        allowance[owner_][spender] = value;
        emit Approval(owner_, spender, value);
    }

    function _transfer(address from, address to, uint256 value) private {
        if (to == address(0)) revert ZeroAddress();
        if (isFrozen[from]) revert FrozenAddress(from);
        if (isFrozen[to]) revert FrozenAddress(to);
        uint256 bal = balanceOf[from];
        if (bal < value) revert InsufficientBalance();
        unchecked {
            balanceOf[from] = bal - value;
            balanceOf[to] += value;
        }
        emit Transfer(from, to, value);
    }
}
