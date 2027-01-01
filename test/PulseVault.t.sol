// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Test} from "forge-std/Test.sol";
import {MockUSDG} from "../contracts/MockUSDG.sol";
import {USDGTreasuryVault} from "../contracts/USDGTreasuryVault.sol";
import {MilestoneStreamEscrow} from "../contracts/MilestoneStreamEscrow.sol";
import {RobinhoodChainAdapter} from "../contracts/RobinhoodChainAdapter.sol";
import {Ownable2StepLite, SafeUSDGLib} from "../contracts/SecurityPrimitives.sol";
import {DeployPulseVault} from "../script/Deploy.s.sol";

contract PlainERC20 {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amt) external { balanceOf[to] += amt; }
    function transfer(address to, uint256 amt) external returns (bool) {
        balanceOf[msg.sender] -= amt;
        balanceOf[to] += amt;
        return true;
    }
}

contract ShortReturnToken {
    function transfer(address, uint256) external pure {
        assembly {
            mstore(0, 1)
            return(0, 1)
        }
    }
    function isFrozen(address) external pure {
        assembly {
            mstore(0, 2)
            return(0, 32)
        }
    }
    function paused() external pure {
        assembly {
            mstore(0, 0)
            return(0, 32)
        }
    }
}

contract CallbackReentryToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    USDGTreasuryVault public targetVault;
    uint256 public observedLpAssets;
    uint256 public observedTotalShares;
    uint256 public observedBucketBalances;
    bool public reenteredWriteSucceeded;
    bool public triggerDepositReentry;
    bool public triggerBucketCheck;

    function mint(address to, uint256 amt) external { balanceOf[to] += amt; }
    function approve(address spender, uint256 amt) external returns (bool) {
        allowance[msg.sender][spender] = amt;
        return true;
    }
    function configure(USDGTreasuryVault v, bool doReenter, bool checkBucket) external {
        targetVault = v;
        triggerDepositReentry = doReenter;
        triggerBucketCheck = checkBucket;
    }
    function transfer(address to, uint256 amt) external returns (bool) {
        balanceOf[msg.sender] -= amt;
        balanceOf[to] += amt;
        return true;
    }
    function transferFrom(address from, address to, uint256 amt) external returns (bool) {
        allowance[from][msg.sender] -= amt;
        balanceOf[from] -= amt;
        balanceOf[to] += amt;
        if (address(targetVault) != address(0)) {
            if (triggerBucketCheck) {
                observedLpAssets = targetVault.lpAssets();
                observedTotalShares = targetVault.totalShares();
                observedBucketBalances = targetVault.totalBucketBalances();
            }
            if (triggerDepositReentry) {
                try targetVault.deposit(1, from, 0) {
                    reenteredWriteSucceeded = true;
                } catch {}
            }
        }
        return true;
    }
}

contract PulseVaultTest is Test {
    MockUSDG usdg;
    USDGTreasuryVault vault;
    MilestoneStreamEscrow escrow;
    RobinhoodChainAdapter adapter;
    PlainERC20 stray;

    uint256 constant SIGNER_PK = 0xB0B1;
    uint256 constant ALICE_PK = 0xA11CE;
    uint256 constant FUNDER_PK = 0xF00D;

    address owner = address(0x1001);
    address compliance = address(0x1002);
    address signer;
    address alice;
    address bob = address(0x2002);
    address carol = address(0x2003);
    address arbiter = address(0x3001);
    address funder;

    uint256 constant ONE = 1e6;

    function setUp() public {
        signer = vm.addr(SIGNER_PK);
        alice = vm.addr(ALICE_PK);
        funder = vm.addr(FUNDER_PK);

        usdg = new MockUSDG(owner, compliance);
        vault = new USDGTreasuryVault(address(usdg), owner, signer);
        escrow = new MilestoneStreamEscrow(address(usdg));
        adapter = new RobinhoodChainAdapter(owner, address(usdg));
        stray = new PlainERC20();

        uint8 payroll = vault.BUCKET_PAYROLL();
        uint8 grants = vault.BUCKET_GRANTS();
        vm.startPrank(owner);
        usdg.mint(alice, 2_000_000 * ONE);
        usdg.mint(bob, 2_000_000 * ONE);
        usdg.mint(carol, 2_000_000 * ONE);
        usdg.mint(funder, 2_000_000 * ONE);
        vault.setBucketPolicy(payroll, 30 days, 150_000 * ONE);
        vault.setBucketPolicy(grants, 30 days, 250_000 * ONE);
        vm.stopPrank();
    }

    function _signPermit(
        uint256 pk,
        address owner_,
        address spender,
        uint256 value,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 structHash = keccak256(
            abi.encode(usdg.PERMIT_TYPEHASH(), owner_, spender, value, nonce, deadline)
        );
        bytes32 digest =
            keccak256(abi.encodePacked("\x19\x01", usdg.DOMAIN_SEPARATOR(), structHash));
        return vm.sign(pk, digest);
    }

    function _signDisburse(
        uint256 pk,
        uint8 bucketId,
        address[] memory recipients,
        uint256[] memory amounts,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 structHash = keccak256(
            abi.encode(
                vault.DISBURSE_TYPEHASH(),
                bucketId,
                keccak256(abi.encodePacked(recipients)),
                keccak256(abi.encodePacked(amounts)),
                nonce,
                deadline
            )
        );
        bytes32 digest =
            keccak256(abi.encodePacked("\x19\x01", vault.DOMAIN_SEPARATOR(), structHash));
        return vm.sign(pk, digest);
    }

    // --- 1. MockUSDG & EIP-2612 Compliance Tests ---

    function test_MockUSDG_MetadataAndFreezeWipe() public {
        assertEq(usdg.decimals(), 6);
        assertEq(usdg.symbol(), "USDG");

        vm.prank(compliance);
        usdg.freeze(bob);
        assertTrue(usdg.isFrozen(bob));

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(MockUSDG.FrozenAddress.selector, bob));
        usdg.transfer(alice, 100 * ONE);

        uint256 supplyBefore = usdg.totalSupply();
        uint256 bobBal = usdg.balanceOf(bob);
        vm.prank(compliance);
        usdg.wipeFrozenAddress(bob);
        assertEq(usdg.balanceOf(bob), 0);
        assertEq(usdg.totalSupply(), supplyBefore - bobBal);

        vm.prank(compliance);
        usdg.unfreeze(bob);
        assertFalse(usdg.isFrozen(bob));
    }

    function test_MockUSDG_PermitReplayAndMalleabilityRejected() public {
        uint256 dl = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(ALICE_PK, alice, address(vault), 500 * ONE, 0, dl);

        usdg.permit(alice, address(vault), 500 * ONE, dl, v, r, s);
        assertEq(usdg.allowance(alice, address(vault)), 500 * ONE);
        assertEq(usdg.nonces(alice), 1);

        // Replay must revert
        vm.expectRevert(MockUSDG.InvalidSignature.selector);
        usdg.permit(alice, address(vault), 500 * ONE, dl, v, r, s);

        // High-s malleable signature must revert
        bytes32 highS = bytes32(
            0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141 - uint256(s)
        );
        uint8 flippedV = v == 27 ? 28 : 27;
        vm.expectRevert(MockUSDG.InvalidSignature.selector);
        usdg.permit(alice, address(vault), 500 * ONE, dl, flippedV, r, highS);

        // Expired deadline must revert
        vm.warp(dl + 1);
        (v, r, s) = _signPermit(ALICE_PK, alice, address(vault), 500 * ONE, 1, dl);
        vm.expectRevert(MockUSDG.PermitExpired.selector);
        usdg.permit(alice, address(vault), 500 * ONE, dl, v, r, s);
    }

    function test_MockUSDG_Ownable2StepAndPause() public {
        vm.prank(owner);
        usdg.transferOwnership(carol);
        assertEq(usdg.owner(), owner);
        vm.prank(carol);
        usdg.acceptOwnership();
        assertEq(usdg.owner(), carol);

        vm.prank(carol);
        usdg.pause();
        vm.prank(alice);
        vm.expectRevert(MockUSDG.EnforcedPause.selector);
        usdg.transfer(bob, ONE);
        vm.prank(carol);
        usdg.unpause();
    }

    // --- 2. USDGTreasuryVault Tests ---

    function test_Vault_InflationAttackBlockedByVirtualOffset() public {
        uint256 bobStart = usdg.balanceOf(bob);
        // Attacker deposits 1 unit (0.000001 USDG)
        vm.startPrank(bob);
        usdg.approve(address(vault), type(uint256).max);
        uint256 bobShares = vault.deposit(1, bob, 1);
        // Attacker directly donates 500,000 USDG trying to inflate share price
        usdg.transfer(address(vault), 500_000 * ONE);
        vm.stopPrank();

        // Victim deposits 100,000 USDG
        uint256 victimDeposit = 100_000 * ONE;
        vm.startPrank(alice);
        usdg.approve(address(vault), victimDeposit);
        uint256 victimShares = vault.deposit(victimDeposit, alice, 1);
        assertGt(victimShares, 0);
        (uint256 victimOut,) = vault.redeem(victimShares, alice, 0);
        vm.stopPrank();

        vm.prank(bob);
        vault.redeem(bobShares, bob, 0);

        // Victim recovers >99.999% and attacker suffers catastrophic loss (cannot steal!)
        assertGe(victimOut, victimDeposit - ONE);
        assertLe(victimOut, victimDeposit);
        assertLt(usdg.balanceOf(bob), bobStart);
        assertTrue(vault.solvencyHealthy());
    }

    function test_Vault_DepositWithPermitAndFrontrunTolerance() public {
        uint256 amt = 50_000 * ONE;
        uint256 dl = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(ALICE_PK, alice, address(vault), amt, 0, dl);

        // Simulate MEV frontrun executing the permit before depositWithPermit
        usdg.permit(alice, address(vault), amt, dl, v, r, s);

        vm.prank(alice);
        uint256 shares = vault.depositWithPermit(amt, alice, amt, dl, v, r, s);
        assertEq(shares, amt);
        assertEq(vault.shareBalance(alice), amt);
    }

    function test_Vault_FrozenRecipientQuarantinedWithoutBatchContagion() public {
        vm.startPrank(funder);
        usdg.approve(address(vault), 100_000 * ONE);
        vault.fundBucket(vault.BUCKET_PAYROLL(), 100_000 * ONE);
        vm.stopPrank();

        // Paxos freezes Bob mid-cycle
        vm.prank(compliance);
        usdg.freeze(bob);

        address[] memory rec = new address[](3);
        rec[0] = alice;
        rec[1] = bob;
        rec[2] = carol;
        uint256[] memory amts = new uint256[](3);
        amts[0] = 20_000 * ONE;
        amts[1] = 30_000 * ONE;
        amts[2] = 25_000 * ONE;

        uint256 aliceBefore = usdg.balanceOf(alice);
        uint256 carolBefore = usdg.balanceOf(carol);
        uint256 bobBefore = usdg.balanceOf(bob);

        uint8 payroll = vault.BUCKET_PAYROLL();
        vm.prank(owner);
        vault.disburseBatch(payroll, rec, amts);

        // Healthy recipients paid immediately; frozen Bob isolated in quarantine!
        assertEq(usdg.balanceOf(alice), aliceBefore + 20_000 * ONE);
        assertEq(usdg.balanceOf(carol), carolBefore + 25_000 * ONE);
        assertEq(usdg.balanceOf(bob), bobBefore);
        assertEq(vault.quarantined(bob), 30_000 * ONE);
        assertEq(vault.totalQuarantined(), 30_000 * ONE);
        assertTrue(vault.solvencyHealthy());

        // Cannot claim while still frozen
        vm.expectRevert(USDGTreasuryVault.AccountStillFrozen.selector);
        vault.claimQuarantined(bob);

        // Once Paxos unfreezes Bob, claim succeeds cleanly
        vm.prank(compliance);
        usdg.unfreeze(bob);
        vault.claimQuarantined(bob);
        assertEq(usdg.balanceOf(bob), bobBefore + 30_000 * ONE);
        assertEq(vault.quarantined(bob), 0);
        assertEq(vault.totalQuarantined(), 0);
    }

    function test_Vault_FrozenLPRedeemZeroDilutionToHealthyLP() public {
        vm.startPrank(alice);
        usdg.approve(address(vault), 100_000 * ONE);
        uint256 aliceShares = vault.deposit(100_000 * ONE, alice, 0);
        vm.stopPrank();

        vm.startPrank(bob);
        usdg.approve(address(vault), 100_000 * ONE);
        uint256 bobShares = vault.deposit(100_000 * ONE, bob, 0);
        vm.stopPrank();

        vm.prank(compliance);
        usdg.freeze(bob);

        vm.prank(bob);
        (uint256 bobAssets, bool wasQuarantined) = vault.redeem(bobShares, bob, 0);
        assertTrue(wasQuarantined);
        assertEq(bobAssets, 100_000 * ONE);
        assertEq(vault.quarantined(bob), 100_000 * ONE);

        // Healthy Alice redeems her exact full 100,000 USDG
        uint256 aliceBalBefore = usdg.balanceOf(alice);
        vm.prank(alice);
        (uint256 aliceAssets, bool aliceQ) = vault.redeem(aliceShares, alice, 0);
        assertFalse(aliceQ);
        assertEq(aliceAssets, 100_000 * ONE);
        assertEq(usdg.balanceOf(alice), aliceBalBefore + 100_000 * ONE);
        assertTrue(vault.solvencyHealthy());
    }

    function test_Vault_EpochCapAndRolloverAndReallocate() public {
        uint8 reserve = vault.BUCKET_RESERVE();
        uint8 payroll = vault.BUCKET_PAYROLL();
        vm.startPrank(funder);
        usdg.approve(address(vault), 300_000 * ONE);
        vault.fundBucket(reserve, 300_000 * ONE);
        vm.stopPrank();

        vm.prank(owner);
        vault.reallocateBucket(reserve, payroll, 250_000 * ONE);

        address[] memory rec = new address[](1);
        rec[0] = alice;
        uint256[] memory amt = new uint256[](1);
        amt[0] = 100_000 * ONE;

        vm.prank(owner);
        vault.disburseBatch(payroll, rec, amt);

        // Exceeds 150k/30d epoch cap
        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.EpochCapExceeded.selector);
        vault.disburseBatch(payroll, rec, amt);

        // Warp past 30d epoch -> cap resets
        vm.warp(block.timestamp + 30 days);
        vm.prank(owner);
        vault.disburseBatch(payroll, rec, amt);
        assertEq(vault.getBucket(payroll).balance, 50_000 * ONE);
    }

    function test_Vault_EIP712SignedDisbursementAndReplayProtection() public {
        uint8 grants = vault.BUCKET_GRANTS();
        vm.startPrank(funder);
        usdg.approve(address(vault), 100_000 * ONE);
        vault.fundBucket(grants, 100_000 * ONE);
        vm.stopPrank();

        address[] memory rec = new address[](2);
        rec[0] = alice;
        rec[1] = carol;
        uint256[] memory amts = new uint256[](2);
        amts[0] = 15_000 * ONE;
        amts[1] = 10_000 * ONE;
        uint256 dl = block.timestamp + 1 days;

        (uint8 v, bytes32 r, bytes32 s) = _signDisburse(SIGNER_PK, grants, rec, amts, 0, dl);

        // Anyone (relayer) can submit valid signed batch
        vm.prank(bob);
        vault.executeSignedDisbursement(grants, rec, amts, dl, v, r, s);
        assertEq(vault.nonces(signer), 1);

        // Replay must revert
        vm.prank(bob);
        vm.expectRevert(USDGTreasuryVault.InvalidSignature.selector);
        vault.executeSignedDisbursement(grants, rec, amts, dl, v, r, s);

        // Tampered amount must revert
        amts[0] = 16_000 * ONE;
        (v, r, s) = _signDisburse(ALICE_PK, grants, rec, amts, 1, dl);
        vm.expectRevert(USDGTreasuryVault.InvalidSignature.selector);
        vault.executeSignedDisbursement(grants, rec, amts, dl, v, r, s);
    }

    function test_Vault_RescueForbidsCoreUSDG() public {
        stray.mint(address(vault), 500);
        vm.prank(owner);
        vault.rescueToken(address(stray), carol, 500);
        assertEq(stray.balanceOf(carol), 500);

        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.CannotRescueCoreAsset.selector);
        vault.rescueToken(address(usdg), carol, 1);
    }

    // --- 3. MilestoneStreamEscrow Tests ---

    function test_Escrow_LinearCliffMilestonesAndCancelClawback() public {
        uint256[] memory ms = new uint256[](2);
        ms[0] = 20_000 * ONE;
        ms[1] = 30_000 * ONE;
        uint64 t0 = uint64(block.timestamp);
        uint64 cliff = t0 + 10 days;
        uint64 end = t0 + 100 days;

        uint256 total = 100_000 * ONE + 50_000 * ONE;
        uint256 dl = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(FUNDER_PK, funder, address(escrow), total, 0, dl);

        vm.prank(funder);
        uint256 id = escrow.createStreamWithPermit(
            alice, arbiter, 100_000 * ONE, ms, t0, cliff, end, dl, v, r, s
        );

        // Before cliff: zero linear vested
        vm.warp(t0 + 5 days);
        assertEq(escrow.claimable(id), 0);

        // At 50% elapsed + milestone 0 approved: 50k + 20k = 70k claimable
        vm.warp(t0 + 50 days);
        vm.prank(arbiter);
        escrow.approveMilestone(id, 0);
        assertEq(escrow.claimable(id), 70_000 * ONE);

        uint256 aliceBefore = usdg.balanceOf(alice);
        vm.prank(alice);
        (uint256 got, bool q) = escrow.withdraw(id);
        assertFalse(q);
        assertEq(got, 70_000 * ONE);
        assertEq(usdg.balanceOf(alice), aliceBefore + 70_000 * ONE);

        // Warp to 70% and cancel: 20k more linear vested owed to Alice, 30k linear + 30k unapproved ms clawed back
        vm.warp(t0 + 70 days);
        uint256 funderBefore = usdg.balanceOf(funder);
        vm.prank(funder);
        uint256 clawback = escrow.cancelStream(id);
        assertEq(clawback, 60_000 * ONE);
        assertEq(usdg.balanceOf(funder), funderBefore + 60_000 * ONE);
        assertEq(escrow.claimable(id), 20_000 * ONE);
        assertTrue(escrow.solvencyHealthy());
    }

    function test_Escrow_DisputeFreezeAndZeroSumResolution() public {
        uint256[] memory ms = new uint256[](1);
        ms[0] = 40_000 * ONE;
        uint64 t0 = uint64(block.timestamp);

        vm.startPrank(funder);
        usdg.approve(address(escrow), 100_000 * ONE);
        uint256 id = escrow.createStream(
            alice, arbiter, 60_000 * ONE, ms, t0, t0, t0 + 60 days
        );
        vm.stopPrank();

        vm.warp(t0 + 30 days);
        vm.prank(arbiter);
        escrow.freezeDispute(id);
        assertEq(escrow.disputeUnlockTime(id), t0 + 30 days + escrow.DISPUTE_DELAY());

        vm.prank(alice);
        vm.expectRevert(MilestoneStreamEscrow.StreamDisputed.selector);
        escrow.withdraw(id);

        // Immediate resolution must revert before DISPUTE_DELAY (24h)
        vm.prank(arbiter);
        vm.expectRevert(MilestoneStreamEscrow.DisputeDelayNotElapsed.selector);
        escrow.resolveDispute(id, 35_000 * ONE, 65_000 * ONE);

        vm.warp(t0 + 30 days + escrow.DISPUTE_DELAY() - 1);
        vm.prank(arbiter);
        vm.expectRevert(MilestoneStreamEscrow.DisputeDelayNotElapsed.selector);
        escrow.resolveDispute(id, 35_000 * ONE, 65_000 * ONE);

        vm.warp(t0 + 30 days + escrow.DISPUTE_DELAY());
        vm.prank(arbiter);
        vm.expectRevert(MilestoneStreamEscrow.InvalidResolution.selector);
        escrow.resolveDispute(id, 50_000 * ONE, 40_000 * ONE);

        uint256 aliceBefore = usdg.balanceOf(alice);
        uint256 funderBefore = usdg.balanceOf(funder);
        vm.prank(arbiter);
        escrow.resolveDispute(id, 35_000 * ONE, 65_000 * ONE);
        assertEq(escrow.disputeUnlockTime(id), 0);
        assertEq(usdg.balanceOf(alice), aliceBefore + 35_000 * ONE);
        assertEq(usdg.balanceOf(funder), funderBefore + 65_000 * ONE);
        assertEq(escrow.totalReserved(), 0);
        assertTrue(escrow.solvencyHealthy());
    }

    function test_Escrow_FrozenRecipientQuarantineAndRecovery() public {
        uint256[] memory ms = new uint256[](0);
        uint64 t0 = uint64(block.timestamp);

        vm.startPrank(funder);
        usdg.approve(address(escrow), 40_000 * ONE);
        uint256 id = escrow.createStream(bob, arbiter, 40_000 * ONE, ms, t0, t0, t0 + 40 days);
        vm.stopPrank();

        vm.warp(t0 + 20 days);
        vm.prank(compliance);
        usdg.freeze(bob);

        vm.prank(bob);
        (uint256 amt, bool wasQ) = escrow.withdraw(id);
        assertTrue(wasQ);
        assertEq(amt, 20_000 * ONE);
        assertEq(escrow.quarantined(bob), 20_000 * ONE);
        assertTrue(escrow.solvencyHealthy());

        vm.prank(compliance);
        usdg.unfreeze(bob);
        escrow.claimQuarantined(bob);
        assertEq(escrow.quarantined(bob), 0);
        assertTrue(escrow.solvencyHealthy());
    }

    // --- 4. RobinhoodChainAdapter & Plain ERC-20 Tolerance ---

    function test_Adapter_CanonicalProfilesAndTelemetry() public view {
        RobinhoodChainAdapter.ChainProfile memory arbOne = adapter.getProfile(42161);
        assertEq(arbOne.usdg, 0x004B506865409877C9fA29bfb1ebA929984B9bbC);
        assertEq(arbOne.oftBridge, 0xC3274Ec3f772D8534575EaAd5231cf250a48b6b6);
        assertTrue(arbOne.hasOfficialUsdg);

        RobinhoodChainAdapter.ChainProfile memory arbSep = adapter.getProfile(421614);
        assertEq(arbSep.usdg, 0xFFC95faa3d63Cde504a05B567C600B78C0b41892);
        assertTrue(arbSep.isTestnet);

        RobinhoodChainAdapter.ChainProfile memory rhMain = adapter.getProfile(4663);
        assertEq(rhMain.usdg, 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168);
        assertFalse(rhMain.isTestnet);

        RobinhoodChainAdapter.ChainProfile memory rhTest = adapter.getProfile(46630);
        assertEq(rhTest.usdg, address(usdg));
        assertTrue(rhTest.isTestnet);

        RobinhoodChainAdapter.TelemetrySnapshot memory snap =
            adapter.getTelemetry(address(vault), address(escrow));
        assertTrue(snap.vaultSolvent);
        assertTrue(snap.escrowSolvent);
        assertFalse(SafeUSDGLib.isFrozenSafe(address(stray), alice));
    }

    // --- 5. Stateless Fuzz Tests ---

    function testFuzz_Vault_ZeroRoundingTheft(uint96 depositAmt, uint96 extraDonation) public {
        uint256 amt = bound(depositAmt, 1, 1_000_000 * ONE);
        uint256 don = bound(extraDonation, 0, 500_000 * ONE);

        if (don > 0) {
            vm.prank(owner);
            usdg.mint(address(vault), don);
        }

        uint256 shares = vault.convertToShares(amt);
        uint256 assetsOut = vault.convertToAssets(shares);
        assertLe(assetsOut, amt);
    }

    function testFuzz_Escrow_CancelConservation(uint32 warpOffset, uint96 linearAmt, uint96 msAmt) public {
        uint256 lin = bound(linearAmt, 1, 500_000 * ONE);
        uint256 m0 = bound(msAmt, 1, 500_000 * ONE);
        uint64 t0 = uint64(block.timestamp);
        uint64 end = t0 + 100 days;

        uint256[] memory ms = new uint256[](1);
        ms[0] = m0;

        vm.startPrank(funder);
        usdg.approve(address(escrow), lin + m0);
        uint256 id = escrow.createStream(alice, arbiter, lin, ms, t0, t0 + 10 days, end);
        vm.stopPrank();

        vm.warp(t0 + bound(warpOffset, 0, 120 days));

        vm.prank(funder);
        uint256 clawback = escrow.cancelStream(id);
        uint256 aliceClaimable = escrow.claimable(id);

        assertEq(clawback + aliceClaimable, lin + m0);
        assertTrue(escrow.solvencyHealthy());
    }

    // --- 6. Adversarial Hardening & Compliance Edge-Case Tests ---

    function test_Vault_FrozenLPCannotBypassFreezeByRedeemingToHealthyReceiver() public {
        vm.startPrank(bob);
        usdg.approve(address(vault), 100_000 * ONE);
        uint256 shares = vault.deposit(100_000 * ONE, bob, 0);
        vm.stopPrank();

        vm.prank(compliance);
        usdg.freeze(bob);

        // Frozen Bob attempting to launder shares out via healthy Carol MUST revert.
        vm.prank(bob);
        vm.expectRevert(USDGTreasuryVault.AccountStillFrozen.selector);
        vault.redeem(shares, carol, 0);
        assertEq(vault.shareBalance(bob), shares);
        assertEq(vault.quarantined(carol), 0);

        // Redeeming to Bob himself still succeeds via quarantine isolation.
        vm.prank(bob);
        (uint256 assets, bool wasQ) = vault.redeem(shares, bob, 0);
        assertTrue(wasQ);
        assertEq(assets, 100_000 * ONE);
        assertEq(vault.quarantined(bob), 100_000 * ONE);
    }

    function test_Vault_HealthyLPRedeemToFrozenReceiverQuarantines() public {
        vm.startPrank(alice);
        usdg.approve(address(vault), 50_000 * ONE);
        uint256 shares = vault.deposit(50_000 * ONE, alice, 0);
        vm.stopPrank();

        vm.prank(compliance);
        usdg.freeze(bob);

        vm.prank(alice);
        (uint256 assets, bool wasQ) = vault.redeem(shares, bob, 0);
        assertTrue(wasQ);
        assertEq(assets, 50_000 * ONE);
        assertEq(vault.quarantined(bob), 50_000 * ONE);
        assertEq(vault.totalShares(), 0);
        assertTrue(vault.solvencyHealthy());

        vm.expectRevert(USDGTreasuryVault.AccountStillFrozen.selector);
        vault.claimQuarantined(bob);

        vm.prank(compliance);
        usdg.unfreeze(bob);
        uint256 bobBefore = usdg.balanceOf(bob);
        vault.claimQuarantined(bob);
        assertEq(usdg.balanceOf(bob), bobBefore + 50_000 * ONE);
    }

    function test_Vault_TokenPauseQuarantinesRedeemAndBatchUntilUnpaused() public {
        uint8 payroll = vault.BUCKET_PAYROLL();
        vm.startPrank(alice);
        usdg.approve(address(vault), 80_000 * ONE);
        uint256 shares = vault.deposit(30_000 * ONE, alice, 0);
        vault.fundBucket(payroll, 50_000 * ONE);
        vm.stopPrank();

        // Paxos pauses global USDG transfers
        vm.prank(owner);
        usdg.pause();

        vm.prank(alice);
        (, bool qRedeem) = vault.redeem(shares, alice, 0);
        assertTrue(qRedeem);

        address[] memory rec = new address[](1);
        rec[0] = carol;
        uint256[] memory amts = new uint256[](1);
        amts[0] = 20_000 * ONE;
        vm.prank(owner);
        vault.disburseBatch(payroll, rec, amts);
        assertEq(vault.quarantined(carol), 20_000 * ONE);
        assertEq(vault.quarantined(alice), 30_000 * ONE);

        vm.expectRevert(USDGTreasuryVault.AccountStillFrozen.selector);
        vault.claimQuarantined(alice);

        // Once Paxos unpauses, both claim cleanly
        vm.prank(owner);
        usdg.unpause();
        vault.claimQuarantined(alice);
        vault.claimQuarantined(carol);
        assertEq(vault.totalQuarantined(), 0);
        assertTrue(vault.solvencyHealthy());
    }

    function test_Vault_ZeroAssetBurnRevertsAfterFullWipe() public {
        vm.startPrank(alice);
        usdg.approve(address(vault), 100_000 * ONE);
        vault.deposit(100_000 * ONE, alice, 0);
        vm.stopPrank();

        // Paxos freezes and wipes the vault address (extreme regulatory scenario)
        vm.startPrank(compliance);
        usdg.freeze(address(vault));
        usdg.wipeFrozenAddress(address(vault));
        vm.stopPrank();

        assertEq(vault.lpAssets(), 0);
        assertEq(vault.convertToAssets(1), 0);

        // Burning 1 dust share for 0 assets must revert SlippageExceeded
        vm.prank(alice);
        vm.expectRevert(USDGTreasuryVault.SlippageExceeded.selector);
        vault.redeem(1, alice, 0);
    }

    function test_Vault_WipeFrozenVaultProtectsBucketUnderflowAndLPAssets() public {
        uint8 ops = vault.BUCKET_OPS();
        vm.startPrank(funder);
        usdg.approve(address(vault), 50_000 * ONE);
        vault.fundBucket(ops, 50_000 * ONE);
        vm.stopPrank();

        vm.startPrank(compliance);
        usdg.freeze(address(vault));
        usdg.wipeFrozenAddress(address(vault));
        vm.stopPrank();

        // No arithmetic underflow on lpAssets(), solvencyHealthy() flags breach
        assertEq(vault.lpAssets(), 0);
        assertFalse(vault.solvencyHealthy());
    }

    function test_Vault_ZeroShareGriefingRevertsOnHugeDonation() public {
        vm.prank(owner);
        usdg.mint(address(vault), 500_000 * ONE);

        vm.startPrank(alice);
        usdg.approve(address(vault), 1);
        vm.expectRevert(USDGTreasuryVault.SlippageExceeded.selector);
        vault.deposit(1, alice, 0);
        vm.stopPrank();
    }

    function test_Vault_ReallocateSelfReverts() public {
        uint8 ops = vault.BUCKET_OPS();
        vm.startPrank(funder);
        usdg.approve(address(vault), 10_000 * ONE);
        vault.fundBucket(ops, 10_000 * ONE);
        vm.stopPrank();

        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.InvalidBucket.selector);
        vault.reallocateBucket(ops, ops, 1_000 * ONE);
    }

    function test_Vault_SetBucketPolicyHugeDurationNoOverflow() public {
        uint8 ops = vault.BUCKET_OPS();
        vm.prank(owner);
        vault.setBucketPolicy(ops, type(uint256).max, 100_000 * ONE);

        vm.startPrank(funder);
        usdg.approve(address(vault), 50_000 * ONE);
        vault.fundBucket(ops, 50_000 * ONE);
        vm.stopPrank();

        address[] memory rec = new address[](1);
        rec[0] = alice;
        uint256[] memory amts = new uint256[](1);
        amts[0] = 10_000 * ONE;

        vm.prank(owner);
        vault.disburseBatch(ops, rec, amts);
        assertEq(vault.getBucket(ops).epochSpent, 10_000 * ONE);
    }

    function test_Vault_DepositWithPermitRevertsWhenVaultPaused() public {
        uint256 amt = 10_000 * ONE;
        uint256 dl = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(ALICE_PK, alice, address(vault), amt, 0, dl);

        vm.prank(owner);
        vault.pause();

        vm.prank(alice);
        vm.expectRevert(USDGTreasuryVault.EnforcedPause.selector);
        vault.depositWithPermit(amt, alice, amt, dl, v, r, s);
        assertEq(usdg.nonces(alice), 0);
    }

    function test_Vault_DepositWithPermitInvalidSigRevertsWhenNoAllowance() public {
        uint256 amt = 10_000 * ONE;
        uint256 dl = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(FUNDER_PK, funder, address(vault), amt, 0, dl);

        vm.prank(alice);
        vm.expectRevert(USDGTreasuryVault.InvalidSignature.selector);
        vault.depositWithPermit(amt, alice, 0, dl, v, r, s);
    }

    function test_Vault_EIP712SignerRotationBlocksOldNonceReplay() public {
        uint8 grants = vault.BUCKET_GRANTS();
        vm.startPrank(funder);
        usdg.approve(address(vault), 100_000 * ONE);
        vault.fundBucket(grants, 100_000 * ONE);
        vm.stopPrank();

        address[] memory rec = new address[](1);
        rec[0] = alice;
        uint256[] memory amts = new uint256[](1);
        amts[0] = 5_000 * ONE;
        uint256 dl = block.timestamp + 1 days;

        (uint8 v0, bytes32 r0, bytes32 s0) = _signDisburse(SIGNER_PK, grants, rec, amts, 0, dl);
        vault.executeSignedDisbursement(grants, rec, amts, dl, v0, r0, s0);
        assertEq(vault.nonces(signer), 1);

        // Rotate signer -> carol -> back to signer; nonce[signer] persists at 1
        vm.prank(owner);
        vault.setPolicySigner(carol);
        vm.prank(owner);
        vault.setPolicySigner(signer);

        vm.expectRevert(USDGTreasuryVault.InvalidSignature.selector);
        vault.executeSignedDisbursement(grants, rec, amts, dl, v0, r0, s0);

        (uint8 v1, bytes32 r1, bytes32 s1) = _signDisburse(SIGNER_PK, grants, rec, amts, 1, dl);
        vault.executeSignedDisbursement(grants, rec, amts, dl, v1, r1, s1);
        assertEq(vault.nonces(signer), 2);
    }

    function test_Vault_EIP712ExpiredAndWrongChainRevert() public {
        uint8 grants = vault.BUCKET_GRANTS();
        vm.startPrank(funder);
        usdg.approve(address(vault), 50_000 * ONE);
        vault.fundBucket(grants, 50_000 * ONE);
        vm.stopPrank();

        address[] memory rec = new address[](1);
        rec[0] = alice;
        uint256[] memory amts = new uint256[](1);
        amts[0] = 1_000 * ONE;
        uint256 dl = block.timestamp + 100;

        (uint8 v, bytes32 r, bytes32 s) = _signDisburse(SIGNER_PK, grants, rec, amts, 0, dl);

        // Fork to a different chainId invalidates the domain separator
        uint256 origChain = block.chainid;
        vm.chainId(421614);
        vm.expectRevert(USDGTreasuryVault.InvalidSignature.selector);
        vault.executeSignedDisbursement(grants, rec, amts, dl, v, r, s);
        vm.chainId(origChain);

        // Past deadline reverts SignatureExpired
        vm.warp(dl + 1);
        vm.expectRevert(USDGTreasuryVault.SignatureExpired.selector);
        vault.executeSignedDisbursement(grants, rec, amts, dl, v, r, s);
    }

    function test_Vault_DuplicateRecipientsAndFreezeMidBatch() public {
        uint8 payroll = vault.BUCKET_PAYROLL();
        vm.startPrank(funder);
        usdg.approve(address(vault), 100_000 * ONE);
        vault.fundBucket(payroll, 100_000 * ONE);
        vm.stopPrank();

        vm.prank(compliance);
        usdg.freeze(bob);

        address[] memory rec = new address[](3);
        rec[0] = bob;
        rec[1] = alice;
        rec[2] = bob;
        uint256[] memory amts = new uint256[](3);
        amts[0] = 10_000 * ONE;
        amts[1] = 15_000 * ONE;
        amts[2] = 20_000 * ONE;

        uint256 aliceBefore = usdg.balanceOf(alice);
        vm.prank(owner);
        vault.disburseBatch(payroll, rec, amts);
        assertEq(usdg.balanceOf(alice), aliceBefore + 15_000 * ONE);
        assertEq(vault.quarantined(bob), 30_000 * ONE);
        assertEq(vault.totalQuarantined(), 30_000 * ONE);
        assertTrue(vault.solvencyHealthy());
    }

    function test_Vault_PauseBlocksAllValueFlowsExceptRescue() public {
        uint8 payroll = vault.BUCKET_PAYROLL();
        vm.startPrank(alice);
        usdg.approve(address(vault), 20_000 * ONE);
        vault.deposit(10_000 * ONE, alice, 0);
        vault.fundBucket(payroll, 10_000 * ONE);
        vm.stopPrank();

        vm.prank(owner);
        vault.pause();

        vm.prank(alice);
        vm.expectRevert(USDGTreasuryVault.EnforcedPause.selector);
        vault.deposit(1 * ONE, alice, 0);

        vm.prank(alice);
        vm.expectRevert(USDGTreasuryVault.EnforcedPause.selector);
        vault.redeem(1 * ONE, alice, 0);

        vm.prank(alice);
        vm.expectRevert(USDGTreasuryVault.EnforcedPause.selector);
        vault.fundBucket(payroll, 1 * ONE);

        uint8 ops = vault.BUCKET_OPS();
        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.EnforcedPause.selector);
        vault.reallocateBucket(payroll, ops, 1 * ONE);

        address[] memory rec = new address[](1);
        rec[0] = alice;
        uint256[] memory amts = new uint256[](1);
        amts[0] = 1 * ONE;
        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.EnforcedPause.selector);
        vault.disburseBatch(payroll, rec, amts);

        vm.expectRevert(USDGTreasuryVault.EnforcedPause.selector);
        vault.claimQuarantined(alice);

        stray.mint(address(vault), 42);
        vm.prank(owner);
        vault.rescueToken(address(stray), carol, 42);
        assertEq(stray.balanceOf(carol), 42);

        vm.prank(owner);
        vault.unpause();
    }

    function test_Escrow_CliffBoundaryExactSeconds() public {
        uint256[] memory ms = new uint256[](0);
        uint64 t0 = uint64(block.timestamp);
        uint64 cliff = t0 + 10 days;
        uint64 end = t0 + 100 days;

        vm.startPrank(funder);
        usdg.approve(address(escrow), 200_000 * ONE);
        uint256 id = escrow.createStream(alice, arbiter, 100_000 * ONE, ms, t0, cliff, end);
        // Full-cliff stream (cliff == end)
        uint256 idCliffEnd = escrow.createStream(alice, arbiter, 100_000 * ONE, ms, t0, end, end);
        vm.stopPrank();

        assertEq(escrow.linearVested(id, cliff - 1), 0);
        assertEq(escrow.linearVested(id, cliff), 10_000 * ONE);
        assertEq(escrow.linearVested(id, end), 100_000 * ONE);
        assertEq(escrow.linearVested(id, end + 50 days), 100_000 * ONE);

        assertEq(escrow.linearVested(idCliffEnd, end - 1), 0);
        assertEq(escrow.linearVested(idCliffEnd, end), 100_000 * ONE);
    }

    function test_Escrow_InvalidSchedulesAndDuplicateMilestoneApprovalRevert() public {
        uint64 t0 = uint64(block.timestamp);
        uint256[] memory empty = new uint256[](0);

        // Zero duration
        vm.prank(funder);
        vm.expectRevert(MilestoneStreamEscrow.InvalidSchedule.selector);
        escrow.createStream(alice, arbiter, 100 * ONE, empty, t0, t0, t0);

        // Cliff before start
        vm.prank(funder);
        vm.expectRevert(MilestoneStreamEscrow.InvalidSchedule.selector);
        escrow.createStream(alice, arbiter, 100 * ONE, empty, t0 + 10, t0, t0 + 100);

        // Cliff after end
        vm.prank(funder);
        vm.expectRevert(MilestoneStreamEscrow.InvalidSchedule.selector);
        escrow.createStream(alice, arbiter, 100 * ONE, empty, t0, t0 + 101, t0 + 100);

        // >16 milestones rejected early even in createStreamWithPermit
        uint256[] memory tooMany = new uint256[](17);
        for (uint256 i = 0; i < 17; i++) tooMany[i] = ONE;
        vm.prank(funder);
        vm.expectRevert(MilestoneStreamEscrow.InvalidSchedule.selector);
        escrow.createStreamWithPermit(
            alice, arbiter, 0, tooMany, t0, t0, t0 + 10 days, t0 + 1 hours, 27, bytes32(0), bytes32(0)
        );

        // Zero milestone rejected
        uint256[] memory zeroMs = new uint256[](1);
        zeroMs[0] = 0;
        vm.prank(funder);
        vm.expectRevert(MilestoneStreamEscrow.ZeroAmount.selector);
        escrow.createStream(alice, arbiter, 100 * ONE, zeroMs, t0, t0, t0 + 10 days);

        // Duplicate milestone approval and out-of-bounds index revert
        uint256[] memory ms = new uint256[](1);
        ms[0] = 5_000 * ONE;
        vm.startPrank(funder);
        usdg.approve(address(escrow), 5_000 * ONE);
        uint256 id = escrow.createStream(alice, arbiter, 0, ms, t0, t0, t0 + 10 days);
        vm.stopPrank();

        vm.prank(arbiter);
        vm.expectRevert(MilestoneStreamEscrow.InvalidMilestone.selector);
        escrow.approveMilestone(id, 1);

        vm.prank(arbiter);
        escrow.approveMilestone(id, 0);

        vm.prank(funder);
        vm.expectRevert(MilestoneStreamEscrow.MilestoneAlreadyApproved.selector);
        escrow.approveMilestone(id, 0);
    }

    function test_Escrow_FrozenFunderClawbackQuarantinedOnCancel() public {
        uint256[] memory ms = new uint256[](0);
        uint64 t0 = uint64(block.timestamp);

        vm.startPrank(funder);
        usdg.approve(address(escrow), 100_000 * ONE);
        uint256 id = escrow.createStream(alice, arbiter, 100_000 * ONE, ms, t0, t0, t0 + 100 days);
        vm.stopPrank();

        vm.warp(t0 + 25 days);
        vm.prank(compliance);
        usdg.freeze(funder);

        vm.prank(funder);
        uint256 clawback = escrow.cancelStream(id);
        assertEq(clawback, 75_000 * ONE);
        assertEq(escrow.quarantined(funder), 75_000 * ONE);
        assertEq(escrow.claimable(id), 25_000 * ONE);
        assertTrue(escrow.solvencyHealthy());

        // Healthy recipient Alice withdraws her vested 25k immediately
        uint256 aliceBefore = usdg.balanceOf(alice);
        vm.prank(alice);
        (uint256 got, bool wasQ) = escrow.withdraw(id);
        assertFalse(wasQ);
        assertEq(got, 25_000 * ONE);
        assertEq(usdg.balanceOf(alice), aliceBefore + 25_000 * ONE);

        // Once funder unfrozen, clawback claim succeeds
        vm.prank(compliance);
        usdg.unfreeze(funder);
        escrow.claimQuarantined(funder);
        assertEq(escrow.totalQuarantined(), 0);
        assertTrue(escrow.solvencyHealthy());
    }

    function test_Escrow_DisputeResolutionWithFrozenPartiesQuarantines() public {
        uint256[] memory ms = new uint256[](0);
        uint64 t0 = uint64(block.timestamp);

        vm.startPrank(funder);
        usdg.approve(address(escrow), 50_000 * ONE);
        uint256 id = escrow.createStream(bob, arbiter, 50_000 * ONE, ms, t0, t0, t0 + 50 days);
        vm.stopPrank();

        vm.prank(arbiter);
        escrow.freezeDispute(id);

        vm.startPrank(compliance);
        usdg.freeze(bob);
        usdg.freeze(funder);
        vm.stopPrank();

        vm.warp(t0 + escrow.DISPUTE_DELAY());
        vm.prank(arbiter);
        escrow.resolveDispute(id, 30_000 * ONE, 20_000 * ONE);
        assertEq(escrow.totalReserved(), 0);
        assertEq(escrow.quarantined(bob), 30_000 * ONE);
        assertEq(escrow.quarantined(funder), 20_000 * ONE);
        assertEq(escrow.totalQuarantined(), 50_000 * ONE);
        assertTrue(escrow.solvencyHealthy());
    }

    function test_Escrow_CreateStreamWithPermitFrontrunTolerance() public {
        uint256[] memory ms = new uint256[](1);
        ms[0] = 10_000 * ONE;
        uint64 t0 = uint64(block.timestamp);
        uint256 total = 30_000 * ONE;
        uint256 dl = t0 + 1 hours;

        (uint8 v, bytes32 r, bytes32 s) = _signPermit(FUNDER_PK, funder, address(escrow), total, 0, dl);
        // MEV frontrun pre-executes the permit
        usdg.permit(funder, address(escrow), total, dl, v, r, s);

        vm.prank(funder);
        uint256 id = escrow.createStreamWithPermit(
            alice, arbiter, 20_000 * ONE, ms, t0, t0, t0 + 30 days, dl, v, r, s
        );
        assertEq(escrow.remainingReserved(id), total);
    }

    function test_Security_Ownable2StepCancelAndZeroAddressGuards() public {
        vm.prank(owner);
        vm.expectRevert(Ownable2StepLite.ZeroAddress.selector);
        vault.transferOwnership(address(0));

        vm.prank(owner);
        vm.expectRevert(Ownable2StepLite.ZeroAddress.selector);
        vault.setPolicySigner(address(0));

        vm.prank(owner);
        vm.expectRevert(Ownable2StepLite.ZeroAddress.selector);
        usdg.setAssetProtectionRole(address(0));

        vm.prank(owner);
        vault.transferOwnership(carol);
        assertEq(vault.pendingOwner(), carol);

        vm.prank(bob);
        vm.expectRevert(Ownable2StepLite.Unauthorized.selector);
        vault.acceptOwnership();

        vm.prank(owner);
        vault.cancelOwnershipTransfer();
        assertEq(vault.pendingOwner(), address(0));

        vm.prank(carol);
        vm.expectRevert(Ownable2StepLite.Unauthorized.selector);
        vault.acceptOwnership();
    }

    function test_Security_SafeUSDGLibRejectsEOAAndMalformedReturnData() public {
        // EOA must never silently pass tryTransfer / safeTransferFrom
        assertFalse(SafeUSDGLib.tryTransfer(bob, alice, 100));
        assertFalse(SafeUSDGLib.isFrozenSafe(bob, alice));
        assertFalse(SafeUSDGLib.isPausedSafe(bob));

        ShortReturnToken weird = new ShortReturnToken();
        assertFalse(SafeUSDGLib.tryTransfer(address(weird), alice, 100));
        // Dirty bool word (2) decodes as true without ABI decode panic
        assertTrue(SafeUSDGLib.isFrozenSafe(address(weird), alice));
        assertFalse(SafeUSDGLib.isPausedSafe(address(weird)));
    }

    function test_Adapter_RejectsZeroChainIdAndEmptyNameAndUnsupportedChain() public {
        vm.prank(owner);
        vm.expectRevert(RobinhoodChainAdapter.InvalidProfile.selector);
        adapter.setProfile(0, "Invalid", address(0), address(0), address(0), true, false, "");

        vm.prank(owner);
        vm.expectRevert(RobinhoodChainAdapter.InvalidProfile.selector);
        adapter.setProfile(99999, "", address(0), address(0), address(0), true, false, "");

        vm.expectRevert(abi.encodeWithSelector(RobinhoodChainAdapter.UnsupportedChain.selector, 99999));
        adapter.getProfile(99999);
    }

    function test_Security_ReadOnlyReentrancyCallbackBlocked() public {
        CallbackReentryToken hookToken = new CallbackReentryToken();
        USDGTreasuryVault hookVault = new USDGTreasuryVault(address(hookToken), owner, signer);
        hookToken.mint(alice, 10_000 * ONE);

        vm.startPrank(alice);
        hookToken.approve(address(hookVault), 10_000 * ONE);
        // Attempt write reentry during deposit()
        hookToken.configure(hookVault, true, false);
        hookVault.deposit(2_000 * ONE, alice, 0);
        assertFalse(hookToken.reenteredWriteSucceeded());

        // Verify bucket accounting is already updated before external pull (no transient lpAssets spike)
        hookToken.configure(hookVault, false, true);
        hookVault.fundBucket(hookVault.BUCKET_PAYROLL(), 3_000 * ONE);
        assertEq(hookToken.observedBucketBalances(), 3_000 * ONE);
        assertEq(hookToken.observedLpAssets(), 2_000 * ONE);
        assertEq(hookToken.observedTotalShares(), 2_000 * ONE);
        vm.stopPrank();
    }

    function testFuzz_Vault_EpochCapNeverExceeded(uint96 a1, uint96 a2) public {
        uint8 payroll = vault.BUCKET_PAYROLL(); // cap = 150,000 USDG / 30d
        uint256 cap = vault.getBucket(payroll).epochCap;
        uint256 x = bound(a1, 1, cap);
        uint256 y = bound(a2, 1, cap);

        vm.startPrank(funder);
        usdg.approve(address(vault), 2 * cap);
        vault.fundBucket(payroll, 2 * cap);
        vm.stopPrank();

        address[] memory rec = new address[](1);
        rec[0] = alice;
        uint256[] memory amt1 = new uint256[](1);
        amt1[0] = x;
        vm.prank(owner);
        vault.disburseBatch(payroll, rec, amt1);

        uint256[] memory amt2 = new uint256[](1);
        amt2[0] = y;
        vm.prank(owner);
        if (x + y > cap) {
            vm.expectRevert(USDGTreasuryVault.EpochCapExceeded.selector);
            vault.disburseBatch(payroll, rec, amt2);
            assertLe(vault.getBucket(payroll).epochSpent, cap);
        } else {
            vault.disburseBatch(payroll, rec, amt2);
            assertEq(vault.getBucket(payroll).epochSpent, x + y);
        }
    }

    function testFuzz_Escrow_LinearVestingMonotonicAndBounded(uint96 linAmt, uint32 tA, uint32 tB) public {
        uint256 lin = bound(linAmt, 1, 500_000 * ONE);
        uint64 t0 = uint64(block.timestamp);
        uint64 cliff = t0 + 10 days;
        uint64 end = t0 + 100 days;
        uint256[] memory ms = new uint256[](0);

        vm.startPrank(funder);
        usdg.approve(address(escrow), lin);
        uint256 id = escrow.createStream(alice, arbiter, lin, ms, t0, cliff, end);
        vm.stopPrank();

        uint256 ts1 = t0 + bound(tA, 0, 130 days);
        uint256 ts2 = t0 + bound(tB, 0, 130 days);
        if (ts1 > ts2) (ts1, ts2) = (ts2, ts1);

        uint256 v1 = escrow.linearVested(id, ts1);
        uint256 v2 = escrow.linearVested(id, ts2);
        assertLe(v1, v2);
        assertLe(v2, lin);
    }

    function testFuzz_Escrow_DisputeResolutionZeroSum(uint96 totalAmt, uint96 recShare) public {
        uint256 total = bound(totalAmt, 1, 500_000 * ONE);
        uint256 recPay = bound(recShare, 0, total);
        uint256 funBack = total - recPay;
        uint64 t0 = uint64(block.timestamp);
        uint256[] memory ms = new uint256[](0);

        vm.startPrank(funder);
        usdg.approve(address(escrow), total);
        uint256 id = escrow.createStream(alice, arbiter, total, ms, t0, t0, t0 + 30 days);
        vm.stopPrank();

        uint256 aliceBefore = usdg.balanceOf(alice);
        uint256 funderBefore = usdg.balanceOf(funder);

        vm.startPrank(arbiter);
        escrow.freezeDispute(id);
        vm.warp(t0 + escrow.DISPUTE_DELAY());
        escrow.resolveDispute(id, recPay, funBack);
        vm.stopPrank();

        assertEq(usdg.balanceOf(alice) - aliceBefore, recPay);
        assertEq(usdg.balanceOf(funder) - funderBefore, funBack);
        assertEq(escrow.totalReserved(), 0);
        assertTrue(escrow.solvencyHealthy());
    }

    // --- 7. Wave 15 Security Hardening & Spec Parity Tests ---

    function test_Escrow_ArbiterCannotBeFunderOrRecipient() public {
        uint64 t0 = uint64(block.timestamp);
        uint256[] memory empty = new uint256[](0);

        // Self-arbitration by funder must revert
        vm.prank(funder);
        vm.expectRevert(MilestoneStreamEscrow.InvalidArbiter.selector);
        escrow.createStream(alice, funder, 1_000 * ONE, empty, t0, t0, t0 + 10 days);

        // Self-arbitration by recipient must revert
        vm.prank(funder);
        vm.expectRevert(MilestoneStreamEscrow.InvalidArbiter.selector);
        escrow.createStream(alice, alice, 1_000 * ONE, empty, t0, t0, t0 + 10 days);

        // Same guard enforced early in createStreamWithPermit (before touching permit nonce)
        uint256 dl = t0 + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(FUNDER_PK, funder, address(escrow), 1_000 * ONE, 0, dl);
        vm.prank(funder);
        vm.expectRevert(MilestoneStreamEscrow.InvalidArbiter.selector);
        escrow.createStreamWithPermit(
            alice, funder, 1_000 * ONE, empty, t0, t0, t0 + 10 days, dl, v, r, s
        );
        assertEq(usdg.nonces(funder), 0);
    }

    function test_Vault_PolicyTimelockEnforcedForLooseningAndInstantForTightening() public {
        uint8 payroll = vault.BUCKET_PAYROLL(); // initially 30 days, 150,000 USDG cap

        // Tightening (lowering cap & lengthening window) executes immediately
        vm.prank(owner);
        vault.setBucketPolicy(payroll, 60 days, 100_000 * ONE);
        assertEq(vault.getBucket(payroll).epochCap, 100_000 * ONE);
        assertEq(vault.getBucket(payroll).epochDuration, 60 days);

        // Removing cap (0 = unlimited), raising cap, or shortening duration MUST revert directly
        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.PolicyTimelockRequired.selector);
        vault.setBucketPolicy(payroll, 60 days, 0);

        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.PolicyTimelockRequired.selector);
        vault.setBucketPolicy(payroll, 60 days, 200_000 * ONE);

        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.PolicyTimelockRequired.selector);
        vault.setBucketPolicy(payroll, 7 days, 100_000 * ONE);

        // Queue loosening policy -> blocked until POLICY_DELAY (24h)
        uint256 queuedAt = block.timestamp;
        vm.prank(owner);
        vault.queueBucketPolicy(payroll, 30 days, 250_000 * ONE);
        assertTrue(vault.getPendingPolicy(payroll).exists);
        assertEq(vault.getPendingPolicy(payroll).executeAfter, queuedAt + vault.POLICY_DELAY());

        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.PolicyTimelockNotElapsed.selector);
        vault.executeBucketPolicy(payroll);

        vm.warp(queuedAt + vault.POLICY_DELAY() - 1);
        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.PolicyTimelockNotElapsed.selector);
        vault.executeBucketPolicy(payroll);

        // Tightening cancels stale pending loosening policy
        vm.prank(owner);
        vault.setBucketPolicy(payroll, 60 days, 80_000 * ONE);
        assertFalse(vault.getPendingPolicy(payroll).exists);
        vm.prank(owner);
        vm.expectRevert(USDGTreasuryVault.NoPendingPolicy.selector);
        vault.executeBucketPolicy(payroll);

        // Explicit cancel works too
        vm.prank(owner);
        vault.queueBucketPolicy(payroll, 30 days, 0);
        vm.prank(owner);
        vault.cancelBucketPolicy(payroll);
        assertFalse(vault.getPendingPolicy(payroll).exists);

        // Full queue -> wait 24h -> execute succeeds for cap=0 (unlimited)
        uint256 t2 = block.timestamp;
        vm.prank(owner);
        vault.queueBucketPolicy(payroll, 30 days, 0);
        vm.warp(t2 + vault.POLICY_DELAY());
        vm.prank(owner);
        vault.executeBucketPolicy(payroll);
        assertEq(vault.getBucket(payroll).epochCap, 0);
        assertEq(vault.getBucket(payroll).epochDuration, 30 days);
        assertFalse(vault.getPendingPolicy(payroll).exists);
    }

    function test_Vault_EIP712MatchesManual32ByteArrayEncoding() public {
        uint8 grants = vault.BUCKET_GRANTS();
        vm.startPrank(funder);
        usdg.approve(address(vault), 50_000 * ONE);
        vault.fundBucket(grants, 50_000 * ONE);
        vm.stopPrank();

        address[] memory rec = new address[](2);
        rec[0] = alice;
        rec[1] = carol;
        uint256[] memory amts = new uint256[](2);
        amts[0] = 5_000 * ONE;
        amts[1] = 7_500 * ONE;
        uint256 dl = block.timestamp + 1 days;

        // Per EIP-712 encodeData for address[] / uint256[], each element is 32-byte word encoded.
        bytes32 specRecipientsHash = keccak256(abi.encode(rec[0], rec[1]));
        bytes32 specAmountsHash = keccak256(abi.encode(amts[0], amts[1]));
        assertEq(specRecipientsHash, keccak256(abi.encodePacked(rec)));
        assertEq(specAmountsHash, keccak256(abi.encodePacked(amts)));

        bytes32 structHash = keccak256(
            abi.encode(vault.DISBURSE_TYPEHASH(), grants, specRecipientsHash, specAmountsHash, 0, dl)
        );
        bytes32 digest =
            keccak256(abi.encodePacked("\x19\x01", vault.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_PK, digest);

        vault.executeSignedDisbursement(grants, rec, amts, dl, v, r, s);
        assertEq(vault.nonces(signer), 1);
    }

    function test_Deploy_RejectsCollapsedArbiterRoles() public {
        DeployPulseVault script = new DeployPulseVault();
        uint256 testPk = uint256(keccak256("pulsevault-unit-test-ephemeral-key"));
        address deployer = vm.addr(testPk);

        vm.setEnv("DEPLOYER_PRIVATE_KEY", vm.toString(testPk));
        vm.setEnv("TREASURY_OWNER", vm.toString(owner));
        vm.setEnv("ARBITER_ADDRESS", vm.toString(deployer));
        vm.expectRevert(
            abi.encodeWithSelector(
                DeployPulseVault.InvalidDeploymentConfig.selector,
                "ARBITER_ADDRESS must differ from deployer and owner"
            )
        );
        script.run();

        vm.setEnv("ARBITER_ADDRESS", vm.toString(owner));
        vm.expectRevert(
            abi.encodeWithSelector(
                DeployPulseVault.InvalidDeploymentConfig.selector,
                "ARBITER_ADDRESS must differ from deployer and owner"
            )
        );
        script.run();
    }

    function test_Vault_DisburseBatchGasSizes_1_10_50() public {
        uint8 ops = vault.BUCKET_OPS();
        vm.startPrank(funder);
        usdg.approve(address(vault), 100_000 * ONE);
        vault.fundBucket(ops, 100_000 * ONE);
        vm.stopPrank();

        uint256[] memory sizes = new uint256[](3);
        sizes[0] = 1;
        sizes[1] = 10;
        sizes[2] = 50;

        for (uint256 k = 0; k < sizes.length; k++) {
            uint256 n = sizes[k];
            address[] memory rec = new address[](n);
            uint256[] memory amts = new uint256[](n);
            for (uint256 i = 0; i < n; i++) {
                rec[i] = address(uint160(0x5000 + i));
                amts[i] = 10 * ONE;
            }
            vm.prank(owner);
            uint256 g0 = gasleft();
            vault.disburseBatch(ops, rec, amts);
            uint256 used = g0 - gasleft();
            assertGt(used, 0);
            emit log_named_uint(string.concat("disburseBatch_gas_", vm.toString(n)), used);
        }
    }
}
