// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Script, console2} from "forge-std/Script.sol";
import {MockUSDG} from "../contracts/MockUSDG.sol";
import {USDGTreasuryVault} from "../contracts/USDGTreasuryVault.sol";
import {MilestoneStreamEscrow} from "../contracts/MilestoneStreamEscrow.sol";
import {RobinhoodChainAdapter} from "../contracts/RobinhoodChainAdapter.sol";

/// @notice Ready-to-run Foundry deployment script for Arbitrum Sepolia (421614) & Robinhood Chain Testnet (46630).
///         Run dry-run locally anytime with zero spend; broadcast only after 2027-02-08 with free testnet ETH!
///
///         Example (Arbitrum Sepolia using official Paxos USDG):
///           forge script script/Deploy.s.sol:DeployPulseVault --rpc-url arbitrum_sepolia --broadcast
///
///         Example (Robinhood Chain Testnet deploying MockUSDG fallback):
///           forge script script/Deploy.s.sol:DeployPulseVault --rpc-url robinhood_testnet --broadcast
contract DeployPulseVault is Script {
    error InvalidDeploymentConfig(string reason);

    address constant ARB_SEPOLIA_USDG = 0xFFC95faa3d63Cde504a05B567C600B78C0b41892;
    address constant ARB_ONE_USDG = 0x004B506865409877C9fA29bfb1ebA929984B9bbC;
    address constant RH_MAINNET_USDG = 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168;

    function run() external {
        // Never fall back to a public Anvil private key or collapse owner/deployer/arbiter roles.
        uint256 deployerPk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        if (deployerPk == 0) revert InvalidDeploymentConfig("DEPLOYER_PRIVATE_KEY required");

        address deployer = vm.addr(deployerPk);
        address owner = vm.envOr("TREASURY_OWNER", deployer);
        address arbiter = vm.envAddress("ARBITER_ADDRESS");
        if (owner == address(0)) revert InvalidDeploymentConfig("TREASURY_OWNER zero");
        if (arbiter == address(0)) revert InvalidDeploymentConfig("ARBITER_ADDRESS zero");
        if (arbiter == deployer || arbiter == owner) {
            revert InvalidDeploymentConfig("ARBITER_ADDRESS must differ from deployer and owner");
        }
        address policySigner = vm.envOr("POLICY_SIGNER", arbiter);
        if (policySigner == address(0)) revert InvalidDeploymentConfig("POLICY_SIGNER zero");
        address configuredUsdg = vm.envOr("USDG_TOKEN_ADDRESS", address(0));

        vm.startBroadcast(deployerPk);

        address usdg = configuredUsdg;
        if (usdg == address(0)) {
            if (block.chainid == 421614) {
                usdg = ARB_SEPOLIA_USDG;
            } else if (block.chainid == 42161) {
                usdg = ARB_ONE_USDG;
            } else if (block.chainid == 4663) {
                usdg = RH_MAINNET_USDG;
            } else {
                MockUSDG mock = new MockUSDG(owner, arbiter);
                usdg = address(mock);
                console2.log("Deployed MockUSDG:", usdg);
            }
        }

        USDGTreasuryVault vault = new USDGTreasuryVault(usdg, owner, policySigner);
        MilestoneStreamEscrow escrow = new MilestoneStreamEscrow(usdg);
        RobinhoodChainAdapter adapter = new RobinhoodChainAdapter(owner, usdg);

        vm.stopBroadcast();

        console2.log("Chain ID:", block.chainid);
        console2.log("USDG Token:", usdg);
        console2.log("USDGTreasuryVault:", address(vault));
        console2.log("MilestoneStreamEscrow:", address(escrow));
        console2.log("RobinhoodChainAdapter:", address(adapter));
    }
}
