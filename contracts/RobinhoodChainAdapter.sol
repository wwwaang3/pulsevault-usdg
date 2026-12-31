// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Ownable2StepLite} from "./SecurityPrimitives.sol";
import {USDGTreasuryVault} from "./USDGTreasuryVault.sol";
import {MilestoneStreamEscrow} from "./MilestoneStreamEscrow.sol";

/// @title RobinhoodChainAdapter
/// @notice Chain-aware deployment profile registry & read-only telemetry adapter for Arbitrum One,
///         Arbitrum Sepolia, Robinhood Chain Mainnet, and Robinhood Chain Testnet.
contract RobinhoodChainAdapter is Ownable2StepLite {
    error UnsupportedChain(uint256 chainId);
    error InvalidProfile();

    struct ChainProfile {
        uint256 chainId;
        string name;
        address usdg;
        address oftBridge;
        address supplyControlOrWeth;
        bool isTestnet;
        bool hasOfficialUsdg;
        string explorerUrl;
    }

    struct TelemetrySnapshot {
        uint256 chainId;
        uint256 blockNumber;
        uint256 blockTimestamp;
        address vault;
        uint256 vaultLpAssets;
        uint256 vaultTotalShares;
        uint256 vaultBucketBalances;
        uint256 vaultQuarantined;
        bool vaultSolvent;
        address escrow;
        uint256 escrowReserved;
        uint256 escrowQuarantined;
        bool escrowSolvent;
    }

    mapping(uint256 => ChainProfile) private _profiles;
    mapping(uint256 => bool) public isSupportedChain;

    event ProfileConfigured(uint256 indexed chainId, string name, address usdg, bool isTestnet);

    constructor(address initialOwner, address localUsdgOverride) Ownable2StepLite(initialOwner) {
        // Verified from https://docs.paxos.com/guides/stablecoin/usdg & https://docs.robinhood.com/chain/
        _setProfile(
            42161,
            "Arbitrum One",
            0x004B506865409877C9fA29bfb1ebA929984B9bbC,
            0xC3274Ec3f772D8534575EaAd5231cf250a48b6b6,
            0x359a1Ee087abD3042151b93eC8EA462D6B27bcb6,
            false,
            true,
            "https://arbiscan.io"
        );
        _setProfile(
            421614,
            "Arbitrum Sepolia",
            0xFFC95faa3d63Cde504a05B567C600B78C0b41892,
            address(0),
            address(0),
            true,
            true,
            "https://sepolia.arbiscan.io"
        );
        _setProfile(
            4663,
            "Robinhood Chain Mainnet",
            0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168,
            address(0),
            0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73,
            false,
            true,
            "https://robinhoodchain.blockscout.com"
        );
        _setProfile(
            46630,
            "Robinhood Chain Testnet",
            localUsdgOverride,
            address(0),
            address(0),
            true,
            false,
            "https://explorer.testnet.chain.robinhood.com"
        );
        if (block.chainid == 31337) {
            _setProfile(
                31337,
                "Local Foundry Anvil",
                localUsdgOverride,
                address(0),
                address(0),
                true,
                false,
                ""
            );
        }
    }

    function setProfile(
        uint256 chainId,
        string calldata name,
        address usdg,
        address oftBridge,
        address supplyControlOrWeth,
        bool isTestnet,
        bool hasOfficialUsdg,
        string calldata explorerUrl
    ) external onlyOwner {
        _setProfile(
            chainId,
            name,
            usdg,
            oftBridge,
            supplyControlOrWeth,
            isTestnet,
            hasOfficialUsdg,
            explorerUrl
        );
    }

    function activeProfile() external view returns (ChainProfile memory) {
        if (!isSupportedChain[block.chainid]) revert UnsupportedChain(block.chainid);
        return _profiles[block.chainid];
    }

    function getProfile(uint256 chainId) external view returns (ChainProfile memory) {
        if (!isSupportedChain[chainId]) revert UnsupportedChain(chainId);
        return _profiles[chainId];
    }

    function getTelemetry(address vaultAddr, address escrowAddr)
        external
        view
        returns (TelemetrySnapshot memory snap)
    {
        snap.chainId = block.chainid;
        snap.blockNumber = block.number;
        snap.blockTimestamp = block.timestamp;
        snap.vault = vaultAddr;
        snap.escrow = escrowAddr;

        if (vaultAddr != address(0)) {
            USDGTreasuryVault vault = USDGTreasuryVault(vaultAddr);
            snap.vaultLpAssets = vault.lpAssets();
            snap.vaultTotalShares = vault.totalShares();
            snap.vaultBucketBalances = vault.totalBucketBalances();
            snap.vaultQuarantined = vault.totalQuarantined();
            snap.vaultSolvent = vault.solvencyHealthy();
        }
        if (escrowAddr != address(0)) {
            MilestoneStreamEscrow escrow = MilestoneStreamEscrow(escrowAddr);
            snap.escrowReserved = escrow.totalReserved();
            snap.escrowQuarantined = escrow.totalQuarantined();
            snap.escrowSolvent = escrow.solvencyHealthy();
        }
    }

    function _setProfile(
        uint256 chainId,
        string memory name,
        address usdg,
        address oftBridge,
        address supplyControlOrWeth,
        bool isTestnet,
        bool hasOfficialUsdg,
        string memory explorerUrl
    ) private {
        if (chainId == 0 || bytes(name).length == 0) revert InvalidProfile();
        _profiles[chainId] = ChainProfile({
            chainId: chainId,
            name: name,
            usdg: usdg,
            oftBridge: oftBridge,
            supplyControlOrWeth: supplyControlOrWeth,
            isTestnet: isTestnet,
            hasOfficialUsdg: hasOfficialUsdg,
            explorerUrl: explorerUrl
        });
        isSupportedChain[chainId] = true;
        emit ProfileConfigured(chainId, name, usdg, isTestnet);
    }
}
