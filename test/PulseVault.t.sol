// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Test} from "forge-std/Test.sol";
import {MockUSDG} from "../contracts/MockUSDG.sol";
import {USDGTreasuryVault} from "../contracts/USDGTreasuryVault.sol";
import {MilestoneStreamEscrow} from "../contracts/MilestoneStreamEscrow.sol";
import {RobinhoodChainAdapter} from "../contracts/RobinhoodChainAdapter.sol";
import {SafeUSDGLib} from "../contracts/SecurityPrimitives.sol";

contract PlainERC20 {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amt) external { balanceOf[to] += amt; }
    function transfer(address to, uint256 amt) external returns (bool) {
        balanceOf[msg.sender] -= amt;
        balanceOf[to] += amt;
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

        vm.prank(alice);
        vm.expectRevert(MilestoneStreamEscrow.StreamDisputed.selector);
        escrow.withdraw(id);

        vm.prank(arbiter);
        vm.expectRevert(MilestoneStreamEscrow.InvalidResolution.selector);
        escrow.resolveDispute(id, 50_000 * ONE, 40_000 * ONE);

        uint256 aliceBefore = usdg.balanceOf(alice);
        uint256 funderBefore = usdg.balanceOf(funder);
        vm.prank(arbiter);
        escrow.resolveDispute(id, 35_000 * ONE, 65_000 * ONE);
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
}
