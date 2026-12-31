# PulseVault USDG — Compliance-Aware Treasury & Milestone Escrow

**Non-custodial Paxos `USDG` programmable treasury, milestone-gated streaming escrow, and freeze-safe settlement vault engineered for Arbitrum and Robinhood Chain.**

Built for **Arbitrum Open House São Paulo: Online Buildathon** (`$100,000 USDG` prize pool: `$55k` Overall + `$15k` Promising Products + `$30k` Milestone Grants · submission window `2027-02-08T03:01Z` → `2027-03-01T02:59Z`).

- **Live Dashboard (GitHub Pages):** https://wwwaang3.github.io/pulsevault-usdg/
- **Narrated Demo Video:** https://wwwaang3.github.io/pulsevault-usdg/media/pulsevault_demo.mp4
- **Repository:** https://github.com/wwwaang3/pulsevault-usdg

> **Verification Honesty Banner:** All smart contracts compile cleanly under `solc 0.8.27` (`cancun`, `viaIR`) and pass **14/14 unit tests + 2×512 fuzz runs (`1,024` runs) + 5/5 stateful invariants (`4,096` calls, `0` reverts)** in Foundry. The strict TypeScript SDK passes **`7/7` `node --test` checks**. All 4 target networks (**Arbitrum Sepolia `421614`**, **Robinhood Chain Testnet `46630`**, **Arbitrum One `42161`**, **Robinhood Chain Mainnet `4663`**) are verified **`LIVE`** read-only. **No mainnet transactions were broadcast and `$0.00` real funds were spent.**

---

## Why Regulated Stablecoin Treasuries Break Naively

Paxos **Global Dollar (`USDG`)** is a regulated 6-decimal stablecoin with built-in asset-protection compliance hooks (`freeze`, `unfreeze`, `wipeFrozenAddress`, `pause`). Standard ERC-4626 vaults and batch payroll contracts fail catastrophically when a single counterparty is frozen:

| Failure Mode | Standard ERC-4626 / Batch Vault | **PulseVault USDG** |
| --- | --- | --- |
| One recipient in payroll batch is Paxos-frozen | **Entire batch reverts** — healthy team gets `$0` | **Quarantine isolation** — healthy recipients paid instantly |
| Frozen LP redeems vault shares | Reverts or traps shared pool accounting | **Burns into `quarantined[addr]`** — `1.000000` peg intact |
| First-depositor donation/inflation attack | Attacker steals victim LP deposit | **`1e6` virtual offset** — victim keeps `>99.999%`, attacker loses |
| Compromised signer drains treasury | Uncapped single-tx drain | **4-bucket epoch caps + EIP-712 chain/nonce signatures** |
| Disputed grant milestone | Manual social deadlock | **Arbiter freeze + atomic zero-sum `resolveDispute`** |
| Plain ERC-20 lacking `isFrozen()` | Reverts on static call | **`SafeUSDGLib.isFrozenSafe()`** gracefully returns `false` |

---

## Smart Contract Suite (`contracts/`)

1. **[`contracts/MockUSDG.sol`](contracts/MockUSDG.sol)** — 6-decimal ERC-20 + EIP-2612 `permit` (EIP-2 low-`s` canonical check, fork-safe `DOMAIN_SEPARATOR`) + Paxos-style `freeze`/`unfreeze`/`wipeFrozenAddress`/`pause` + `Ownable2Step`. For local testing and testnets lacking canonical USDG.
2. **[`contracts/USDGTreasuryVault.sol`](contracts/USDGTreasuryVault.sol)** — ERC-4626-style LP share pool (`VIRTUAL_ASSETS = VIRTUAL_SHARES = 1e6`) strictly isolated from 4 programmable treasury buckets (`PAYROLL`, `GRANTS`, `OPS`, `RESERVE`) with rolling epoch caps, frontrun-safe `depositWithPermit`, EIP-712 batched disbursements, freeze quarantine recovery (`claimQuarantined`), and `rescueToken` forbidding `address(usdg)`.
3. **[`contracts/MilestoneStreamEscrow.sol`](contracts/MilestoneStreamEscrow.sol)** — Linear cliff vesting + up to 16 discrete milestones, replay-safe EIP-2612 `createStreamWithPermit`, arbiter dispute freeze & atomic zero-sum resolution, pro-rata cancellation clawback, and freeze-safe quarantine payouts.
4. **[`contracts/RobinhoodChainAdapter.sol`](contracts/RobinhoodChainAdapter.sol)** — Canonical deployment profiles for **Arbitrum One (`42161`)**, **Arbitrum Sepolia (`421614`)**, **Robinhood Chain Mainnet (`4663`)**, **Robinhood Chain Testnet (`46630`)**, and single-call `getTelemetry(vault, escrow)` snapshots.

---

## Live Read-Only Chain Telemetry (`$0.00` Spend)

Verified on `2026-12-31` via `node scripts/verify-chains.mjs` (full JSON in [`deployments/chain-telemetry.json`](deployments/chain-telemetry.json)):

| Network | Status | Chain ID | Live Block | Paxos USDG Contract | Verified Supply |
| --- | :---: | ---: | ---: | --- | ---: |
| **Arbitrum Sepolia** | `LIVE` | `421614` | `342,797,836` | `0xFFC95faa3d63Cde504a05B567C600B78C0b41892` | `981,906.27 USDG` |
| **Robinhood Chain Testnet** | `LIVE` | `46630` | `170,885,291` | *No canonical testnet USDG — `MockUSDG` fallback* | — |
| **Arbitrum One** | `LIVE` | `42161` | `538,341,374` | `0x004B506865409877C9fA29bfb1ebA929984B9bbC` | `74,190,874.15 USDG` |
| **Robinhood Chain Mainnet** | `LIVE` | `4663` | `150,450,398` | `0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168` | `529,309,673.57 USDG` |

> Arbitrum One LayerZero OFT bridge (`0xC3274Ec3f772D8534575EaAd5231cf250a48b6b6`) also verified live (`708` bytes).

---

## Verification Results

### Foundry (`solc 0.8.27`, `cancun`, `viaIR`)
- **Unit tests:** `14/14 PASS`
- **Fuzz tests:** `2/2 PASS` × `512` runs = **`1,024` runs** (`testFuzz_Vault_ZeroRoundingTheft`, `testFuzz_Escrow_CancelConservation`)
- **Stateful invariants (`StdInvariant`):** **`5/5 PASS`** across `128` runs × `32` depth = **`4,096` calls, `0` reverts**
  - `invariant_VaultAlwaysSolvent`
  - `invariant_EscrowAlwaysSolvent`
  - `invariant_BucketSumMatchesTotal`
  - `invariant_GlobalSupplyConserved`
  - `invariant_ZeroRoundingProfitability`
- **Deploy dry-run (`script/Deploy.s.sol`):** `6,384,606` gas (`0` errors)

### TypeScript Risk & Policy SDK (`src/`)
- `tsc --noEmit` (strict, `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`): **PASS**
- `npm run test:sdk` (`node --test`): **`7/7 PASS`** (58 ms)

---

## Quickstart & Feb 8 Testnet Deploy Guide

```bash
# Run full local verification ($0.00 spend)
forge test --summary
npm install && npm run typecheck && npm run test:sdk
node scripts/verify-chains.mjs

# Deploy to Arbitrum Sepolia (auto-wires official Paxos USDG!)
cp .env.example .env   # set testnet-only DEPLOYER_PRIVATE_KEY
forge script script/Deploy.s.sol:DeployPulseVault \
  --rpc-url arbitrum_sepolia --broadcast

# Deploy to Robinhood Chain Testnet (deploys MockUSDG fallback)
forge script script/Deploy.s.sol:DeployPulseVault \
  --rpc-url robinhood_testnet --broadcast
```

---

## Honest Scope & Threat Model

- **Zero mainnet spend:** All tests, fuzz runs, invariants, and deploy dry-runs executed locally.
- **`wipeFrozenAddress(vault)` edge case:** If Paxos legally seizes funds held directly inside a vault contract, `lpAssets()` guards against arithmetic underflow and preserves bucket invariants; recovering socialized shortfall requires off-chain governance action.
- **Browser UI (`docs/`):** Tabs 1–3 simulate Solidity 6-decimal math deterministically in-browser; Tab 4 displays verified live RPC telemetry with a live re-verify button.

## Screenshots

| Treasury & Runway Studio | Milestone & Streaming Escrow |
| --- | --- |
| ![Treasury Studio](docs/media/01-treasury-studio.jpg) | ![Milestone Escrow](docs/media/02-milestone-escrow.jpg) |

| Paxos Compliance & Freeze Lab | Live Chains & Foundry Proofs |
| --- | --- |
| ![Compliance Lab](docs/media/03-compliance-lab.jpg) | ![Live Chains](docs/media/04-chain-tests.jpg) |

## License

MIT
