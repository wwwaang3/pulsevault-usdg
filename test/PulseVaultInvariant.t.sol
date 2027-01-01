// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {MockUSDG} from "../contracts/MockUSDG.sol";
import {USDGTreasuryVault} from "../contracts/USDGTreasuryVault.sol";
import {MilestoneStreamEscrow} from "../contracts/MilestoneStreamEscrow.sol";

contract PulseVaultHandler is Test {
    MockUSDG public usdg;
    USDGTreasuryVault public vault;
    MilestoneStreamEscrow public escrow;

    address public owner;
    address public compliance;
    address[] public actors;
    uint256[] public streamIds;
    uint256 public ghostDonations;
    uint256 public ghostPolicyTimelockViolations;
    uint256 public ghostDisputeDelayViolations;

    uint256 constant ONE = 1e6;

    constructor(
        MockUSDG _usdg,
        USDGTreasuryVault _vault,
        MilestoneStreamEscrow _escrow,
        address _owner,
        address _compliance
    ) {
        usdg = _usdg;
        vault = _vault;
        escrow = _escrow;
        owner = _owner;
        compliance = _compliance;

        actors.push(address(0xA1));
        actors.push(address(0xA2));
        actors.push(address(0xA3));
        actors.push(address(0xA4));

        vm.startPrank(owner);
        for (uint256 i = 0; i < actors.length; i++) {
            usdg.mint(actors[i], 5_000_000 * ONE);
        }
        vm.stopPrank();
    }

    function deposit(uint256 actorIdx, uint96 rawAmt) external {
        address a = actors[actorIdx % actors.length];
        uint256 amt = bound(rawAmt, 1, 200_000 * ONE);
        if (usdg.paused() || usdg.balanceOf(a) < amt || usdg.isFrozen(a)) return;
        vm.prank(a);
        try usdg.approve(address(vault), amt) returns (bool ok) {
            if (!ok) return;
        } catch {
            return;
        }
        vm.prank(a);
        try vault.deposit(amt, a, 0) {} catch {}
    }

    function redeem(uint256 actorIdx, uint96 rawShares) external {
        address a = actors[actorIdx % actors.length];
        uint256 bal = vault.shareBalance(a);
        if (bal == 0) return;
        uint256 shares = bound(rawShares, 1, bal);
        vm.prank(a);
        try vault.redeem(shares, a, 0) {} catch {}
    }

    function fundBucket(uint256 actorIdx, uint8 rawBucket, uint96 rawAmt) external {
        address a = actors[actorIdx % actors.length];
        uint8 b = rawBucket % 4;
        uint256 amt = bound(rawAmt, 1, 100_000 * ONE);
        if (usdg.paused() || usdg.balanceOf(a) < amt || usdg.isFrozen(a)) return;
        vm.prank(a);
        try usdg.approve(address(vault), amt) returns (bool ok) {
            if (!ok) return;
        } catch {
            return;
        }
        vm.prank(a);
        try vault.fundBucket(b, amt) {} catch {}
    }

    function disburseTwo(uint8 rawBucket, uint256 idx0, uint256 idx1, uint96 rawAmt) external {
        uint8 b = rawBucket % 4;
        uint256 avail = vault.getBucket(b).balance;
        if (avail < 2) return;
        uint256 each = bound(rawAmt, 1, avail / 2);

        address[] memory rec = new address[](2);
        rec[0] = actors[idx0 % actors.length];
        rec[1] = actors[idx1 % actors.length];
        uint256[] memory amts = new uint256[](2);
        amts[0] = each;
        amts[1] = each;

        vm.prank(owner);
        try vault.disburseBatch(b, rec, amts) {} catch {}
    }

    function toggleFreeze(uint256 actorIdx, bool shouldFreeze) external {
        address a = actors[actorIdx % actors.length];
        vm.prank(compliance);
        if (shouldFreeze) {
            usdg.freeze(a);
        } else {
            usdg.unfreeze(a);
        }
    }

    function redeemTo(uint256 actorIdx, uint256 recvIdx, uint96 rawShares) external {
        address a = actors[actorIdx % actors.length];
        address r = actors[recvIdx % actors.length];
        uint256 bal = vault.shareBalance(a);
        if (bal == 0) return;
        uint256 shares = bound(rawShares, 1, bal);
        vm.prank(a);
        try vault.redeem(shares, r, 0) {} catch {}
    }

    function reallocateBucket(uint8 rawFrom, uint8 rawTo, uint96 rawAmt) external {
        uint8 fromB = rawFrom % 4;
        uint8 toB = rawTo % 4;
        if (fromB == toB) return;
        uint256 avail = vault.getBucket(fromB).balance;
        if (avail == 0) return;
        uint256 amt = bound(rawAmt, 1, avail);
        vm.prank(owner);
        try vault.reallocateBucket(fromB, toB, amt) {} catch {}
    }

    function toggleTokenPause(bool shouldPause) external {
        vm.prank(owner);
        if (shouldPause) {
            usdg.pause();
        } else {
            usdg.unpause();
        }
    }

    function approveMilestone(uint256 streamIdx) external {
        if (streamIds.length == 0) return;
        uint256 id = streamIds[streamIdx % streamIds.length];
        vm.prank(owner);
        try escrow.approveMilestone(id, 0) {} catch {}
    }

    function freezeDispute(uint256 streamIdx) external {
        if (streamIds.length == 0) return;
        uint256 id = streamIds[streamIdx % streamIds.length];
        vm.prank(owner);
        try escrow.freezeDispute(id) {} catch {}
    }

    function resolveDispute(uint256 streamIdx, uint256 splitBps) external {
        if (streamIds.length == 0) return;
        uint256 id = streamIds[streamIdx % streamIds.length];
        MilestoneStreamEscrow.Stream memory s = escrow.getStream(id);
        bool tooEarly = !s.disputed || block.timestamp < uint256(s.disputedAt) + escrow.DISPUTE_DELAY();
        uint256 rem = escrow.remainingReserved(id);
        uint256 recPay = (rem * bound(splitBps, 0, 10_000)) / 10_000;
        vm.prank(owner);
        try escrow.resolveDispute(id, recPay, rem - recPay) {
            if (tooEarly) ghostDisputeDelayViolations++;
        } catch {}
    }

    function directSetBucketPolicy(uint8 rawBucket, uint96 rawCap, uint32 rawDur) external {
        uint8 b = rawBucket % 4;
        USDGTreasuryVault.BucketConfig memory prev = vault.getBucket(b);
        uint256 newDur = bound(rawDur, 1 days, 90 days);
        uint256 newCap = rawCap % 5 == 0 ? 0 : bound(rawCap, 1 * ONE, 600_000 * ONE);
        bool loosening = prev.epochCap > 0
            && (newCap == 0 || newCap > prev.epochCap || newDur < prev.epochDuration);
        vm.prank(owner);
        try vault.setBucketPolicy(b, newDur, newCap) {
            if (loosening) ghostPolicyTimelockViolations++;
        } catch {}
    }

    function queueBucketPolicy(uint8 rawBucket, uint96 rawCap, uint32 rawDur) external {
        uint8 b = rawBucket % 4;
        uint256 newDur = bound(rawDur, 1 days, 90 days);
        uint256 newCap = rawCap % 5 == 0 ? 0 : bound(rawCap, 1 * ONE, 600_000 * ONE);
        vm.prank(owner);
        try vault.queueBucketPolicy(b, newDur, newCap) {} catch {}
    }

    function executeBucketPolicy(uint8 rawBucket) external {
        uint8 b = rawBucket % 4;
        USDGTreasuryVault.PendingPolicy memory p = vault.getPendingPolicy(b);
        bool tooEarly = !p.exists || block.timestamp < p.executeAfter;
        vm.prank(owner);
        try vault.executeBucketPolicy(b) {
            if (tooEarly) ghostPolicyTimelockViolations++;
        } catch {}
    }

    function claimVaultQuarantine(uint256 actorIdx) external {
        address a = actors[actorIdx % actors.length];
        try vault.claimQuarantined(a) {} catch {}
    }

    function createStream(uint256 funderIdx, uint256 recIdx, uint96 rawLin) external {
        address f = actors[funderIdx % actors.length];
        address r = actors[recIdx % actors.length];
        uint256 lin = bound(rawLin, 100, 100_000 * ONE);
        if (usdg.paused() || usdg.balanceOf(f) < lin + 500 || usdg.isFrozen(f)) return;

        uint256[] memory ms = new uint256[](1);
        ms[0] = 500;

        uint64 t0 = uint64(block.timestamp);
        vm.prank(f);
        try usdg.approve(address(escrow), lin + 500) returns (bool ok) {
            if (!ok) return;
        } catch {
            return;
        }
        vm.prank(f);
        try escrow.createStream(r, owner, lin, ms, t0, t0, t0 + 30 days) returns (uint256 id) {
            streamIds.push(id);
        } catch {}
    }

    function withdrawStream(uint256 streamIdx) external {
        if (streamIds.length == 0) return;
        uint256 id = streamIds[streamIdx % streamIds.length];
        address r = escrow.getStream(id).recipient;
        vm.prank(r);
        try escrow.withdraw(id) {} catch {}
    }

    function cancelStream(uint256 streamIdx) external {
        if (streamIds.length == 0) return;
        uint256 id = streamIds[streamIdx % streamIds.length];
        address f = escrow.getStream(id).funder;
        vm.prank(f);
        try escrow.cancelStream(id) {} catch {}
    }

    function claimEscrowQuarantine(uint256 actorIdx) external {
        address a = actors[actorIdx % actors.length];
        try escrow.claimQuarantined(a) {} catch {}
    }

    function warpTime(uint32 delta) external {
        vm.warp(block.timestamp + bound(delta, 1, 7 days));
    }

    function donateStray(uint96 rawAmt) external {
        uint256 amt = bound(rawAmt, 1, 10_000 * ONE);
        vm.prank(owner);
        usdg.mint(address(vault), amt);
        ghostDonations += amt;
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }
}

contract PulseVaultInvariantTest is StdInvariant, Test {
    MockUSDG usdg;
    USDGTreasuryVault vault;
    MilestoneStreamEscrow escrow;
    PulseVaultHandler handler;

    address owner = address(0x1001);
    address compliance = address(0x1002);
    address signer = address(0x1003);

    function setUp() public {
        usdg = new MockUSDG(owner, compliance);
        vault = new USDGTreasuryVault(address(usdg), owner, signer);
        escrow = new MilestoneStreamEscrow(address(usdg));

        uint8 payroll = vault.BUCKET_PAYROLL();
        vm.prank(owner);
        vault.setBucketPolicy(payroll, 30 days, 300_000 * 1e6);

        handler = new PulseVaultHandler(usdg, vault, escrow, owner, compliance);
        targetContract(address(handler));
    }

    function invariant_VaultAlwaysSolvent() public view {
        assertTrue(vault.solvencyHealthy());
        assertGe(
            usdg.balanceOf(address(vault)),
            vault.totalBucketBalances() + vault.totalQuarantined()
        );
    }

    function invariant_EscrowAlwaysSolvent() public view {
        assertTrue(escrow.solvencyHealthy());
        assertGe(
            usdg.balanceOf(address(escrow)),
            escrow.totalReserved() + escrow.totalQuarantined()
        );
    }

    function invariant_BucketSumMatchesTotal() public view {
        uint256 sum;
        for (uint8 i = 0; i < 4; i++) {
            sum += vault.getBucket(i).balance;
        }
        assertEq(sum, vault.totalBucketBalances());
    }

    function invariant_GlobalSupplyConserved() public view {
        uint256 sum = usdg.balanceOf(address(vault)) + usdg.balanceOf(address(escrow));
        uint256 count = handler.actorCount();
        for (uint256 i = 0; i < count; i++) {
            sum += usdg.balanceOf(handler.actors(i));
        }
        assertEq(sum, usdg.totalSupply());
    }

    function invariant_ZeroRoundingProfitability() public view {
        uint256 probe = 10_000 * 1e6;
        assertLe(vault.convertToAssets(vault.convertToShares(probe)), probe);
    }

    function invariant_VaultShareSumMatchesTotalShares() public view {
        uint256 sum;
        uint256 count = handler.actorCount();
        for (uint256 i = 0; i < count; i++) {
            sum += vault.shareBalance(handler.actors(i));
        }
        assertEq(sum, vault.totalShares());
    }

    function invariant_QuarantineSumMatchesTotal() public view {
        uint256 vSum;
        uint256 eSum;
        uint256 count = handler.actorCount();
        for (uint256 i = 0; i < count; i++) {
            address a = handler.actors(i);
            vSum += vault.quarantined(a);
            eSum += escrow.quarantined(a);
        }
        assertEq(vSum, vault.totalQuarantined());
        assertEq(eSum, escrow.totalQuarantined());
    }

    function invariant_QuarantineNeverExceedsBalances() public view {
        assertLe(vault.totalQuarantined(), usdg.balanceOf(address(vault)));
        assertLe(escrow.totalQuarantined(), usdg.balanceOf(address(escrow)));
    }

    function invariant_TimelocksAndArbiterSeparationEnforced() public view {
        assertEq(handler.ghostPolicyTimelockViolations(), 0);
        assertEq(handler.ghostDisputeDelayViolations(), 0);

        uint256 nextId = escrow.nextStreamId();
        for (uint256 id = 1; id < nextId; id++) {
            MilestoneStreamEscrow.Stream memory s = escrow.getStream(id);
            assertTrue(s.arbiter != s.funder && s.arbiter != s.recipient);
            if (s.disputed) {
                assertGt(s.disputedAt, 0);
            }
        }
    }
}
