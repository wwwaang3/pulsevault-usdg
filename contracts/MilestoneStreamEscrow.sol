// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {IUSDG} from "./interfaces/IUSDG.sol";
import {ReentrancyGuardLite, SafeUSDGLib} from "./SecurityPrimitives.sol";

/// @title MilestoneStreamEscrow
/// @notice Linear + milestone-gated Paxos USDG grant & payroll streaming escrow.
///         Features:
///           - Replay-safe EIP-2612 permit funding
///           - Hybrid vesting: linear time stream with cliff + discrete arbiter/funder-approved milestones
///           - Arbiter dispute freeze + atomic zero-sum resolution
///           - Pro-rata cancellation clawback preserving already-vested linear + approved milestones
///           - Paxos-freeze quarantine isolation so frozen recipients never break solvency invariants
contract MilestoneStreamEscrow is ReentrancyGuardLite {
    error ZeroAddress();
    error ZeroAmount();
    error InvalidSchedule();
    error InvalidArbiter();
    error Unauthorized();
    error StreamCancelled();
    error StreamDisputed();
    error StreamNotDisputed();
    error DisputeDelayNotElapsed();
    error InvalidMilestone();
    error MilestoneAlreadyApproved();
    error InvalidResolution();
    error NothingToClaim();
    error AccountStillFrozen();
    error InvalidSignature();

    uint256 public constant DISPUTE_DELAY = 24 hours;

    struct Milestone {
        uint256 amount;
        bool approved;
    }

    struct Stream {
        address funder;
        address recipient;
        address arbiter;
        uint256 totalDeposit;
        uint256 linearAmount;
        uint256 milestoneApprovedAmount;
        uint256 withdrawn;
        uint256 clawedBack;
        uint64 startTime;
        uint64 cliffTime;
        uint64 endTime;
        uint64 cancelledAt;
        uint256 frozenLinearAtCancel;
        bool disputed;
        bool cancelled;
        uint8 milestoneCount;
        uint64 disputedAt;
    }

    IUSDG public immutable usdg;
    uint256 public nextStreamId = 1;
    uint256 public totalReserved;
    uint256 public totalQuarantined;

    mapping(uint256 => Stream) private _streams;
    mapping(uint256 => mapping(uint8 => Milestone)) private _milestones;
    mapping(address => uint256) public quarantined;

    event StreamCreated(
        uint256 indexed streamId,
        address indexed funder,
        address indexed recipient,
        address arbiter,
        uint256 linearAmount,
        uint256 milestoneTotal,
        uint64 startTime,
        uint64 cliffTime,
        uint64 endTime
    );
    event MilestoneApproved(uint256 indexed streamId, uint8 indexed milestoneIndex, uint256 amount);
    event Withdrawn(uint256 indexed streamId, address indexed recipient, uint256 amount, bool quarantined);
    event DisputeFrozen(uint256 indexed streamId, address indexed arbiter, uint64 unlockTime);
    event DisputeResolved(
        uint256 indexed streamId,
        address indexed arbiter,
        uint256 recipientPayout,
        uint256 funderClawback
    );
    event StreamCancelledEvent(uint256 indexed streamId, uint256 owedToRecipient, uint256 clawback);
    event QuarantinedClaimed(address indexed account, uint256 amount);

    constructor(address usdgToken) {
        if (usdgToken == address(0)) revert ZeroAddress();
        usdg = IUSDG(usdgToken);
    }

    // --- Creation ---

    function createStream(
        address recipient,
        address arbiter,
        uint256 linearAmount,
        uint256[] calldata milestoneAmounts,
        uint64 startTime,
        uint64 cliffTime,
        uint64 endTime
    ) public nonReentrant returns (uint256 streamId) {
        if (recipient == address(0) || arbiter == address(0)) revert ZeroAddress();
        if (arbiter == msg.sender || arbiter == recipient) revert InvalidArbiter();
        if (endTime <= startTime || cliffTime < startTime || cliffTime > endTime) {
            revert InvalidSchedule();
        }
        if (milestoneAmounts.length > 16) revert InvalidSchedule();

        uint256 milestoneTotal;
        for (uint256 i = 0; i < milestoneAmounts.length; i++) {
            if (milestoneAmounts[i] == 0) revert ZeroAmount();
            milestoneTotal += milestoneAmounts[i];
        }
        uint256 totalDeposit = linearAmount + milestoneTotal;
        if (totalDeposit == 0) revert ZeroAmount();

        streamId = nextStreamId++;
        Stream storage s = _streams[streamId];
        s.funder = msg.sender;
        s.recipient = recipient;
        s.arbiter = arbiter;
        s.totalDeposit = totalDeposit;
        s.linearAmount = linearAmount;
        s.startTime = startTime;
        s.cliffTime = cliffTime;
        s.endTime = endTime;
        s.milestoneCount = uint8(milestoneAmounts.length);

        for (uint8 i = 0; i < milestoneAmounts.length; i++) {
            _milestones[streamId][i] = Milestone({amount: milestoneAmounts[i], approved: false});
        }

        totalReserved += totalDeposit;

        // CEI: persist stream state and reserve balance before external token pull.
        SafeUSDGLib.safeTransferFrom(address(usdg), msg.sender, address(this), totalDeposit);

        emit StreamCreated(
            streamId,
            msg.sender,
            recipient,
            arbiter,
            linearAmount,
            milestoneTotal,
            startTime,
            cliffTime,
            endTime
        );
    }

    /// @notice Replay-safe EIP-2612 permit funding wrapper for `createStream`.
    function createStreamWithPermit(
        address recipient,
        address arbiter,
        uint256 linearAmount,
        uint256[] calldata milestoneAmounts,
        uint64 startTime,
        uint64 cliffTime,
        uint64 endTime,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external returns (uint256 streamId) {
        if (recipient == address(0) || arbiter == address(0)) revert ZeroAddress();
        if (arbiter == msg.sender || arbiter == recipient) revert InvalidArbiter();
        if (endTime <= startTime || cliffTime < startTime || cliffTime > endTime) {
            revert InvalidSchedule();
        }
        if (milestoneAmounts.length > 16) revert InvalidSchedule();

        uint256 total = linearAmount;
        for (uint256 i = 0; i < milestoneAmounts.length; i++) {
            if (milestoneAmounts[i] == 0) revert ZeroAmount();
            total += milestoneAmounts[i];
        }
        if (total == 0) revert ZeroAmount();

        if (usdg.allowance(msg.sender, address(this)) < total) {
            try usdg.permit(msg.sender, address(this), total, deadline, v, r, s) {} catch {
                if (usdg.allowance(msg.sender, address(this)) < total) revert InvalidSignature();
            }
        }
        return createStream(
            recipient, arbiter, linearAmount, milestoneAmounts, startTime, cliffTime, endTime
        );
    }

    // --- Views ---

    function getStream(uint256 streamId) external view returns (Stream memory) {
        return _streams[streamId];
    }

    function getMilestone(uint256 streamId, uint8 idx) external view returns (Milestone memory) {
        return _milestones[streamId][idx];
    }

    function linearVested(uint256 streamId, uint256 timestamp) public view returns (uint256) {
        Stream storage s = _streams[streamId];
        if (s.cancelled) {
            return s.frozenLinearAtCancel;
        }
        if (s.linearAmount == 0 || timestamp < s.cliffTime || timestamp <= s.startTime) {
            return 0;
        }
        if (timestamp >= s.endTime) {
            return s.linearAmount;
        }
        uint256 elapsed = timestamp - s.startTime;
        uint256 duration = s.endTime - s.startTime;
        return (s.linearAmount * elapsed) / duration;
    }

    function claimable(uint256 streamId) public view returns (uint256) {
        Stream storage s = _streams[streamId];
        if (s.funder == address(0) || s.disputed) return 0;
        uint256 vested = linearVested(streamId, block.timestamp) + s.milestoneApprovedAmount;
        uint256 maxPossible = s.totalDeposit - s.clawedBack;
        if (vested > maxPossible) vested = maxPossible;
        return vested > s.withdrawn ? vested - s.withdrawn : 0;
    }

    function remainingReserved(uint256 streamId) public view returns (uint256) {
        Stream storage s = _streams[streamId];
        return s.totalDeposit - s.withdrawn - s.clawedBack;
    }

    function solvencyHealthy() external view returns (bool) {
        return usdg.balanceOf(address(this)) >= totalReserved + totalQuarantined;
    }

    // --- Milestones, Withdrawals, Cancellation & Disputes ---

    function approveMilestone(uint256 streamId, uint8 idx) external {
        Stream storage s = _streams[streamId];
        if (msg.sender != s.funder && msg.sender != s.arbiter) revert Unauthorized();
        if (s.cancelled) revert StreamCancelled();
        if (s.disputed) revert StreamDisputed();
        if (idx >= s.milestoneCount) revert InvalidMilestone();

        Milestone storage m = _milestones[streamId][idx];
        if (m.approved) revert MilestoneAlreadyApproved();
        m.approved = true;
        s.milestoneApprovedAmount += m.amount;
        emit MilestoneApproved(streamId, idx, m.amount);
    }

    function withdraw(uint256 streamId)
        external
        nonReentrant
        returns (uint256 amount, bool wasQuarantined)
    {
        Stream storage s = _streams[streamId];
        if (msg.sender != s.recipient) revert Unauthorized();
        if (s.disputed) revert StreamDisputed();

        amount = claimable(streamId);
        if (amount == 0) revert NothingToClaim();

        // CEI
        s.withdrawn += amount;
        totalReserved -= amount;
        wasQuarantined = _payoutOrQuarantine(s.recipient, amount);

        emit Withdrawn(streamId, s.recipient, amount, wasQuarantined);
    }

    function cancelStream(uint256 streamId) external nonReentrant returns (uint256 clawback) {
        Stream storage s = _streams[streamId];
        if (msg.sender != s.funder) revert Unauthorized();
        if (s.cancelled) revert StreamCancelled();
        if (s.disputed) revert StreamDisputed();

        uint256 linVested = linearVested(streamId, block.timestamp);
        uint256 totalVested = linVested + s.milestoneApprovedAmount;
        if (totalVested < s.withdrawn) totalVested = s.withdrawn;

        uint256 owed = totalVested - s.withdrawn;
        uint256 remaining = remainingReserved(streamId);
        clawback = remaining > owed ? remaining - owed : 0;

        s.cancelled = true;
        s.cancelledAt = uint64(block.timestamp);
        s.frozenLinearAtCancel = linVested;
        s.clawedBack += clawback;
        totalReserved -= clawback;

        if (clawback > 0) {
            _payoutOrQuarantine(s.funder, clawback);
        }

        emit StreamCancelledEvent(streamId, owed, clawback);
    }

    function disputeUnlockTime(uint256 streamId) external view returns (uint256) {
        Stream storage s = _streams[streamId];
        return s.disputed ? uint256(s.disputedAt) + DISPUTE_DELAY : 0;
    }

    function freezeDispute(uint256 streamId) external {
        Stream storage s = _streams[streamId];
        if (msg.sender != s.arbiter) revert Unauthorized();
        if (s.cancelled) revert StreamCancelled();
        if (s.disputed) revert StreamDisputed();
        s.disputed = true;
        s.disputedAt = uint64(block.timestamp);
        emit DisputeFrozen(streamId, msg.sender, uint64(block.timestamp + DISPUTE_DELAY));
    }

    function resolveDispute(uint256 streamId, uint256 recipientPayout, uint256 funderClawback)
        external
        nonReentrant
    {
        Stream storage s = _streams[streamId];
        if (msg.sender != s.arbiter) revert Unauthorized();
        if (!s.disputed) revert StreamNotDisputed();
        if (block.timestamp < uint256(s.disputedAt) + DISPUTE_DELAY) {
            revert DisputeDelayNotElapsed();
        }

        uint256 remaining = remainingReserved(streamId);
        if (recipientPayout + funderClawback != remaining) revert InvalidResolution();

        // Finalize stream atomically
        s.disputed = false;
        s.disputedAt = 0;
        s.cancelled = true;
        s.cancelledAt = uint64(block.timestamp);
        s.withdrawn += recipientPayout;
        s.clawedBack += funderClawback;
        s.frozenLinearAtCancel = 0;
        s.milestoneApprovedAmount = 0;
        totalReserved -= remaining;

        if (recipientPayout > 0) {
            _payoutOrQuarantine(s.recipient, recipientPayout);
        }
        if (funderClawback > 0) {
            _payoutOrQuarantine(s.funder, funderClawback);
        }

        emit DisputeResolved(streamId, msg.sender, recipientPayout, funderClawback);
    }

    function claimQuarantined(address account) external nonReentrant {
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

    function _payoutOrQuarantine(address to, uint256 amount) private returns (bool wasQuarantined) {
        bool frozen = SafeUSDGLib.isPausedSafe(address(usdg))
            || SafeUSDGLib.isFrozenSafe(address(usdg), to);
        if (frozen || !SafeUSDGLib.tryTransfer(address(usdg), to, amount)) {
            quarantined[to] += amount;
            totalQuarantined += amount;
            return true;
        }
        return false;
    }
}
