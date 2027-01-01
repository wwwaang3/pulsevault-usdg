# PulseVault USDG — Compliance-Aware Treasury & Milestone Escrow

**Non-custodial Paxos `USDG` programmable treasury, milestone-gated streaming escrow, and freeze-safe settlement vault engineered for Arbitrum and Robinhood Chain.**

Built for **Arbitrum Open House São Paulo: Online Buildathon** (`$100,000 USDG` prize pool: `$55k` Overall + `$15k` Promising Products + `$30k` Milestone Grants · submission window `2027-02-08T03:01Z` → `2027-03-01T02:59Z`).

- **Live Dashboard (GitHub Pages):** https://wwwaang3.github.io/pulsevault-usdg/
- **Narrated Demo Video:** https://wwwaang3.github.io/pulsevault-usdg/media/pulsevault_demo.mp4
- **Repository:** https://github.com/wwwaang3/pulsevault-usdg
- **CI Workflow Template:** [`ci/ci.yml`](ci/ci.yml) *(move to `.github/workflows/ci.yml` via GitHub web UI or a token with `workflow` scope)*

> **Verification Honesty Banner:** All smart contracts compile cleanly under `solc 0.8.27` (`cancun`, `viaIR`) and pass **42/42 unit tests + 5×512 fuzz runs (`2,560` runs) + 9/9 stateful invariants (`12,288` calls, `0` reverts)** in Foundry. The strict TypeScript SDK passes **`24/24` `node --test` checks** and powers the dashboard's live **Monte Carlo Runway Fan Chart** via `docs/risk.js`. All 4 target networks (**Arbitrum Sepolia `421614`**, **Robinhood Chain Testnet `46630`**, **Arbitrum One `42161`**, **Robinhood Chain Mainnet `4663`**) are verified **`LIVE`** read-only. **No mainnet transactions were broadcast and `$0.00` real funds were spent.**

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
2. **[`contracts/USDGTreasuryVault.sol`](contracts/USDGTreasuryVault.sol)** — ERC-4626-style LP share pool (`VIRTUAL_ASSETS = VIRTUAL_SHARES = 1e6`) strictly isolated from 4 programmable treasury buckets (`PAYROLL`, `GRANTS`, `OPS`, `RESERVE`) with rolling epoch caps, a **24-hour policy timelock (`POLICY_DELAY`)** on loosening changes (setting `epochCap = 0` unlimited, raising a finite cap, or shortening `epochDuration`), frontrun-safe `depositWithPermit`, EIP-712 batched disbursements, freeze quarantine recovery (`claimQuarantined`), and `rescueToken` forbidding `address(usdg)`.
3. **[`contracts/MilestoneStreamEscrow.sol`](contracts/MilestoneStreamEscrow.sol)** — Linear cliff vesting + up to 16 discrete milestones, replay-safe EIP-2612 `createStreamWithPermit`, **strict arbiter separation (`arbiter != funder && arbiter != recipient`)**, arbiter dispute freeze with a **24-hour resolution timelock (`DISPUTE_DELAY`)** before atomic zero-sum `resolveDispute`, pro-rata cancellation clawback, and freeze-safe quarantine payouts.
4. **[`contracts/RobinhoodChainAdapter.sol`](contracts/RobinhoodChainAdapter.sol)** — Canonical deployment profiles for **Arbitrum One (`42161`)**, **Arbitrum Sepolia (`421614`)**, **Robinhood Chain Mainnet (`4663`)**, **Robinhood Chain Testnet (`46630`)**, and single-call `getTelemetry(vault, escrow)` snapshots.

---

## Architecture: USDG × Arbitrum × Robinhood Chain (& Optional Stylus)

```text
  Paxos USDG (6 dec · EIP-2612 · isFrozen / paused)
     ├── Arbitrum One (42161) / Sepolia (421614)      ──► official Paxos USDG proxy
     ├── Robinhood Chain Mainnet (4663, Orbit L2)     ──► official Paxos USDG proxy
     └── Robinhood Chain Testnet (46630, Orbit L2)    ──► MockUSDG parity fallback
                │
                ▼
     USDGTreasuryVault.sol  (LP pool + 4 epoch-capped buckets + 24h POLICY_DELAY)
     MilestoneStreamEscrow.sol  (cliff + 16 milestones + arbiter != funder/recipient + 24h DISPUTE_DELAY)
     RobinhoodChainAdapter.sol  (4-chain registry + single-call telemetry)
```

### Why Solidity `0.8.27` (`cancun`, `viaIR`) for Production vs. Optional Stylus (Rust/WASM)

Production contracts are **intentionally written in Solidity `0.8.27` (`cancun`, `viaIR`)** — there is no Stylus Rust contract in this repository today — to maximize Trail of Bits / Paxos auditability, native ERC-20/EIP-712/EIP-2612 compatibility, and single-toolchain CI reliability. Measured gas usage from `forge test --match-test test_Vault_DisburseBatchGasSizes_1_10_50 -vv`:

| Workload | Measured Solidity Gas (`cancun`, cold recipients) | Stylus (Rust/WASM) Fit | Choice |
| --- | ---: | --- | --- |
| `disburseBatch` (1 recipient) | `119,243` gas | Storage/external-call bound — minimal speedup | **Solidity** |
| `disburseBatch` (10 recipients) | `386,966` gas (`~38.7k` / recipient) | Storage/external-call bound — minimal speedup | **Solidity** |
| `disburseBatch` (50 recipients) | `1,575,407` gas (`~31.5k` / recipient) | Amortized `~29.7k` marginal gas/recipient | **Solidity** |
| Timelock, epoch caps & quarantine state | ~`20k–45k` gas state delta | Extra WASM-to-EVM host-call overhead | **Solidity** |
| Future on-chain Merkle / Monte Carlo policy scorer | Compute-loop heavy in EVM | `10–100×` cheaper CPU & memory | **Optional Stylus module** |

---

## Live Read-Only Chain Telemetry (`$0.00` Spend)

Verified on `2026-12-31T14:48:18Z` via `node scripts/verify-chains.mjs` (full JSON in [`deployments/chain-telemetry.json`](deployments/chain-telemetry.json)):

| Network | Status | Chain ID | Live Block | Paxos USDG Contract | Verified Supply |
| --- | :---: | ---: | ---: | --- | ---: |
| **Arbitrum Sepolia** | `LIVE` | `421614` | `342,844,891` | `0xFFC95faa3d63Cde504a05B567C600B78C0b41892` | `981,906.27 USDG` |
| **Robinhood Chain Testnet** | `LIVE` | `46630` | `170,928,530` | *No canonical testnet USDG — `MockUSDG` fallback* | — |
| **Arbitrum One** | `LIVE` | `42161` | `538,384,563` | `0x004B506865409877C9fA29bfb1ebA929984B9bbC` | `74,466,871.42 USDG` |
| **Robinhood Chain Mainnet** | `LIVE` | `4663` | `150,547,314` | `0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168` | `528,850,108.15 USDG` |

> Arbitrum One LayerZero OFT bridge (`0xC3274Ec3f772D8534575EaAd5231cf250a48b6b6`) also verified live (`708` bytes).

---

## Verification Results

### Foundry (`solc 0.8.27`, `cancun`, `viaIR`)
- **Unit tests:** `42/42 PASS` (compliance freeze/unfreeze/wipe/pause, freeze-bypass prevention, EIP-2612 frontrun/replay/malleability, EIP-712 chain/expiry/rotation/32-byte array spec parity, epoch caps, **24h policy timelock**, **arbiter separation + 24h dispute delay**, cliff boundaries, 2-step ownership cancel, read-only reentrancy, malformed ERC-20 tolerance, `Deploy.s.sol` role-collapse guard, `disburseBatch` gas profile for 1/10/50 recipients)
- **Fuzz tests:** `5/5 PASS` × `512` runs = **`2,560` runs** (`ZeroRoundingTheft`, `EpochCapNeverExceeded`, `CancelConservation`, `LinearVestingMonotonicAndBounded`, `DisputeResolutionZeroSum`)
- **Stateful invariants (`StdInvariant`):** **`9/9 PASS`** across `256` runs × `48` depth = **`12,288` calls, `0` reverts**
  - `invariant_VaultAlwaysSolvent`
  - `invariant_EscrowAlwaysSolvent`
  - `invariant_BucketSumMatchesTotal`
  - `invariant_GlobalSupplyConserved`
  - `invariant_ZeroRoundingProfitability`
  - `invariant_VaultShareSumMatchesTotalShares`
  - `invariant_QuarantineSumMatchesTotal`
  - `invariant_QuarantineNeverExceedsBalances`
  - `invariant_TimelocksAndArbiterSeparationEnforced`

### TypeScript Risk & Policy SDK (`src/`)
- `tsc --noEmit` (strict, `noUncheckedIndexedAccess`, `exactOptionalPropertyTypes`): **PASS**
- `npm run build` (`dist/` + synced `docs/risk.js`): **PASS**
- `npm run test:sdk` (`node --test`): **`24/24 PASS`** (~95 ms) — includes deterministic seeded Monte-Carlo runway stress simulation with `monthlyBands` (`p10/p50/p90` fan chart data wired live into Tab 1), shock drawdowns, frozen-account haircut/wipe modeling, cliff boundary math, and NaN/negative/overflow guards

### Adversarial & Wave-15 Security Hardening Fixes
- **HIGH — `MilestoneStreamEscrow.createStream()` / `createStreamWithPermit()`:** Rejected `arbiter == msg.sender || arbiter == recipient` (`InvalidArbiter()`), eliminating self-arbitrated clawback.
- **HIGH — `MilestoneStreamEscrow.freezeDispute()` / `resolveDispute()`:** Added **`DISPUTE_DELAY = 24 hours`** challenge timelock (`disputedAt` packed into existing slot) and `disputeUnlockTime(streamId)` view.
- **HIGH — `USDGTreasuryVault.setBucketPolicy()`:** Enforced **`POLICY_DELAY = 24 hours`** queue/execute timelock (`queueBucketPolicy` / `executeBucketPolicy` / `cancelBucketPolicy`) for loosening changes — removing a cap (`epochCap = 0`, unlimited), raising a finite cap, or shortening `epochDuration`. Tightening (initial finite cap, lowering cap, or lengthening duration) remains immediate as an emergency circuit breaker and cancels stale queued loosenings.
- **HIGH — `script/Deploy.s.sol`:** Removed silent public Anvil private key fallback (`vm.envUint("DEPLOYER_PRIVATE_KEY")` required) and forbade `ARBITER_ADDRESS == deployer || ARBITER_ADDRESS == owner`.
- **HIGH — `USDGTreasuryVault.redeem()`:** Prevented a frozen LP caller from bypassing a Paxos freeze by redeeming to a different (unfrozen) `receiver` (`AccountStillFrozen()` revert when `callerFrozen && receiver != msg.sender`).
- **MEDIUM — `USDGTreasuryVault.redeem()`:** Guarded against burning shares for `0` assets after catastrophic `wipeFrozenAddress(vault)` (`assets == 0 || assets < minAssets` reverts `SlippageExceeded()`).
- **MEDIUM — `USDGTreasuryVault.setBucketPolicy()` / `_disburseBatchInternal()`:** Replaced `b.epochStart + epochDuration` with overflow-safe subtraction (`block.timestamp - b.epochStart >= epochDuration`).
- **MEDIUM — `USDGTreasuryVault.reallocateBucket()`:** Blocked self-reallocation (`fromBucket == toBucket`).
- **MEDIUM — `USDGTreasuryVault` / `MilestoneStreamEscrow` CEI hardening:** Updated `totalShares`/`shareBalance`, `_buckets`/`totalBucketBalances`, and `totalReserved`/stream state *before* `safeTransferFrom` to close theoretical read-only reentrancy windows.
- **MEDIUM — `SafeUSDGLib`:** Added `token.code.length == 0` guard (prevents silent phantom success on EOAs) and assembly bool decoding for short/malformed/dirty return words across `tryTransfer`, `safeTransferFrom`, `isFrozenSafe`, and `isPausedSafe`.
- **LOW — `USDGTreasuryVault.depositWithPermit()` / `MilestoneStreamEscrow.createStreamWithPermit()`:** Added `whenNotPaused` early check and pre-permit schedule/length validation.
- **LOW — `Ownable2StepLite` / `RobinhoodChainAdapter`:** Added `cancelOwnershipTransfer()` and rejected `chainId == 0` or empty profile names.

---

## Quickstart & Feb 8 Testnet Deploy Guide

```bash
# Run full local verification ($0.00 spend)
forge test --summary
npm install && npm run typecheck && npm run test:sdk
node scripts/verify-chains.mjs

# Deploy to Arbitrum Sepolia (auto-wires official Paxos USDG!)
cp .env.example .env   # set testnet-only DEPLOYER_PRIVATE_KEY & distinct ARBITER_ADDRESS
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
- **Browser UI (`docs/`):** Tabs 1–3 run deterministic 6-decimal math client-side (Tab 1 imports `simulateMonteCarloRunway` directly from synced `docs/risk.js`). The header includes an optional **read-only EIP-1193 wallet connect** button (`eth_getBalance`, `balanceOf`, `isFrozen` only — zero transactions or signatures; graceful offline/no-wallet fallback). Tab 4 displays verified live RPC telemetry with a live re-verify button.

## Screenshots

| Treasury & Runway Studio | Milestone & Streaming Escrow |
| --- | --- |
| ![Treasury Studio](docs/media/01-treasury-studio.jpg) | ![Milestone Escrow](docs/media/02-milestone-escrow.jpg) |

| Paxos Compliance & Freeze Lab | Live Chains & Foundry Proofs |
| --- | --- |
| ![Compliance Lab](docs/media/03-compliance-lab.jpg) | ![Live Chains](docs/media/04-chain-tests.jpg) |

## License

MIT
