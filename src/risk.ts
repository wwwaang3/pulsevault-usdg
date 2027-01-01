/**
 * PulseVault USDG — Strict TypeScript Risk, Runway, Stress & Escrow Policy SDK.
 * Zero runtime dependencies; deterministic 6-decimal integer USDG math mirroring Solidity contracts.
 */

export const USDG_DECIMALS = 6;
export const USDG_UNIT = 1_000_000n;
export const VIRTUAL_OFFSET = 1_000_000n;

export type BucketName = "PAYROLL" | "GRANTS" | "OPS" | "RESERVE";
export type AlertLevel = "OK" | "WARN" | "CRITICAL" | "CAP_BREACH";

export interface BucketState {
  name: BucketName;
  balanceUsdg: bigint;
  epochCapUsdg: bigint;
  epochSpentUsdg: bigint;
  monthlyBurnUsdg: bigint;
  epochDurationDays: number;
}

export interface RunwayPoint {
  month: number;
  remainingUsdg: bigint;
  monthlyOutflowUsdg: bigint;
  inflowUsdg: bigint;
}

export interface RunwayReport {
  totalLiquidUsdg: bigint;
  monthlyNetBurnUsdg: bigint;
  runwayMonths: number; // Infinity if net burn <= 0
  alertLevel: AlertLevel;
  depletionMonth: number | null;
  curve: RunwayPoint[];
}

export interface StressPoint {
  shockPct: number;
  redeemOrFreezeUsdg: bigint;
  healthyRemainingUsdg: bigint;
  coverageRatioBps: number;
  sharePriceMicro: bigint; // 1_000_000 = 1.000000 USDG/share
}

export interface BurnAlert {
  bucket: BucketName;
  utilizationBps: number;
  projectedEpochSpendUsdg: bigint;
  level: AlertLevel;
  message: string;
}

export interface MilestoneSpec {
  title: string;
  amountUsdg: bigint;
}

export interface EscrowScheduleInput {
  funder: string;
  recipient: string;
  arbiter: string;
  chainId: number;
  linearUsdg: bigint;
  milestones: MilestoneSpec[];
  startUnix: number;
  cliffDays: number;
  durationDays: number;
}

export interface EscrowScheduleOutput {
  schemaVersion: "pulsevault.escrow.v1";
  chainId: number;
  token: "USDG";
  decimals: 6;
  funder: string;
  recipient: string;
  arbiter: string;
  startTime: number;
  cliffTime: number;
  endTime: number;
  linearAmount: string;
  milestoneAmounts: string[];
  milestoneTitles: string[];
  totalDeposit: string;
  solvencyCheck: boolean;
}

export interface ChainProfile {
  chainId: number;
  name: string;
  isTestnet: boolean;
  rpcUrl: string;
  explorerUrl: string;
  usdgAddress: string | null;
  oftBridgeAddress: string | null;
  hasOfficialUsdg: boolean;
}

export const CHAIN_PROFILES: readonly ChainProfile[] = [
  {
    chainId: 42161,
    name: "Arbitrum One",
    isTestnet: false,
    rpcUrl: "https://arb1.arbitrum.io/rpc",
    explorerUrl: "https://arbiscan.io",
    usdgAddress: "0x004B506865409877C9fA29bfb1ebA929984B9bbC",
    oftBridgeAddress: "0xC3274Ec3f772D8534575EaAd5231cf250a48b6b6",
    hasOfficialUsdg: true,
  },
  {
    chainId: 421614,
    name: "Arbitrum Sepolia",
    isTestnet: true,
    rpcUrl: "https://sepolia-rollup.arbitrum.io/rpc",
    explorerUrl: "https://sepolia.arbiscan.io",
    usdgAddress: "0xFFC95faa3d63Cde504a05B567C600B78C0b41892",
    oftBridgeAddress: null,
    hasOfficialUsdg: true,
  },
  {
    chainId: 4663,
    name: "Robinhood Chain Mainnet",
    isTestnet: false,
    rpcUrl: "https://rpc.mainnet.chain.robinhood.com",
    explorerUrl: "https://robinhoodchain.blockscout.com",
    usdgAddress: "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168",
    oftBridgeAddress: null,
    hasOfficialUsdg: true,
  },
  {
    chainId: 46630,
    name: "Robinhood Chain Testnet",
    isTestnet: true,
    rpcUrl: "https://rpc.testnet.chain.robinhood.com",
    explorerUrl: "https://explorer.testnet.chain.robinhood.com",
    usdgAddress: null,
    oftBridgeAddress: null,
    hasOfficialUsdg: false,
  },
] as const;

export function parseUsdg(amount: string): bigint {
  const trimmed = amount.trim();
  if (!/^\d+(\.\d{1,6})?$/.test(trimmed)) {
    throw new Error(`Invalid USDG amount: "${amount}"`);
  }
  const [whole, frac = ""] = trimmed.split(".");
  return BigInt(whole ?? "0") * USDG_UNIT + BigInt(frac.padEnd(USDG_DECIMALS, "0"));
}

export function formatUsdg(raw: bigint, fractionDigits = 2): string {
  const neg = raw < 0n;
  const abs = neg ? -raw : raw;
  const whole = abs / USDG_UNIT;
  const frac = (abs % USDG_UNIT).toString().padStart(USDG_DECIMALS, "0");
  const wholeStr = whole.toString().replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  const sliced = frac.slice(0, Math.min(Math.max(fractionDigits, 0), USDG_DECIMALS));
  return `${neg ? "-" : ""}${wholeStr}${sliced.length > 0 ? `.${sliced}` : ""}`;
}

export function convertToShares(assets: bigint, lpAssets: bigint, totalShares: bigint): bigint {
  if (assets < 0n || lpAssets < 0n || totalShares < 0n) {
    throw new Error("Negative input to convertToShares");
  }
  return (assets * (totalShares + VIRTUAL_OFFSET)) / (lpAssets + VIRTUAL_OFFSET);
}

export function convertToAssets(shares: bigint, lpAssets: bigint, totalShares: bigint): bigint {
  if (shares < 0n || lpAssets < 0n || totalShares < 0n) {
    throw new Error("Negative input to convertToAssets");
  }
  return (shares * (lpAssets + VIRTUAL_OFFSET)) / (totalShares + VIRTUAL_OFFSET);
}

export interface MonteCarloOptions {
  simulations?: number;
  horizonMonths?: number;
  burnVolatilityPct?: number; // e.g., 15 => ±15% monthly burn noise
  inflowVolatilityPct?: number; // e.g., 25 => ±25% monthly inflow noise
  seed?: number;
  freezeShockProbPerMonth?: number; // 0..1 probability of a freeze haircut event each month
  freezeHaircutPct?: number; // 0..100 fraction of liquid USDG locked on freeze event
  shockDrawdownPct?: number; // 0..100 one-time drawdown shock
  shockMonth?: number; // 1..horizonMonths
}

export interface MonteCarloBandPoint {
  month: number;
  p10Usdg: bigint;
  p50Usdg: bigint;
  p90Usdg: bigint;
}

export interface MonteCarloReport {
  seed: number;
  simulations: number;
  horizonMonths: number;
  p10RunwayMonths: number;
  p50RunwayMonths: number;
  p90RunwayMonths: number;
  p10EndingUsdg: bigint;
  p50EndingUsdg: bigint;
  p90EndingUsdg: bigint;
  depletionProbabilityPct: number;
  avgMaxDrawdownBps: number;
  monthlyBands: MonteCarloBandPoint[];
}

export interface FrozenHaircutResult {
  totalPoolUsdg: bigint;
  frozenUsdg: bigint;
  quarantinedUsdg: bigint;
  wipedLossUsdg: bigint;
  healthyRemainingUsdg: bigint;
  reservedLiabilitiesUsdg: bigint;
  shortfallUsdg: bigint;
  solvencyHealthy: boolean;
  healthyLpSharePriceMicro: bigint;
}

export function createSeededRng(seed: number): () => number {
  if (!Number.isFinite(seed)) {
    throw new Error("PRNG seed must be finite");
  }
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function assertFiniteInRange(val: number, label: string, min: number, max: number): void {
  if (!Number.isFinite(val) || val < min || val > max) {
    throw new Error(`${label} must be finite in ${min}..${max}, got ${val}`);
  }
}

export function simulateRunway(
  buckets: readonly BucketState[],
  monthlyInflowUsdg: bigint = 0n,
  horizonMonths = 24
): RunwayReport {
  if (!Number.isInteger(horizonMonths) || horizonMonths <= 0 || horizonMonths > 120) {
    throw new Error("horizonMonths must be an integer in 1..120");
  }
  if (monthlyInflowUsdg < 0n) {
    throw new Error("monthlyInflowUsdg must be non-negative");
  }
  for (const b of buckets) {
    if (b.balanceUsdg < 0n || b.monthlyBurnUsdg < 0n || b.epochCapUsdg < 0n || b.epochSpentUsdg < 0n) {
      throw new Error(`Negative balance or burn in bucket ${b.name}`);
    }
  }
  const totalLiquidUsdg = buckets.reduce((acc, b) => acc + b.balanceUsdg, 0n);
  const grossMonthlyBurn = buckets.reduce((acc, b) => acc + b.monthlyBurnUsdg, 0n);
  const monthlyNetBurnUsdg = grossMonthlyBurn - monthlyInflowUsdg;

  const curve: RunwayPoint[] = [];
  let rem = totalLiquidUsdg;
  let depletionMonth: number | null = null;

  for (let m = 1; m <= horizonMonths; m++) {
    rem = rem + monthlyInflowUsdg;
    if (rem > grossMonthlyBurn) {
      rem -= grossMonthlyBurn;
    } else {
      rem = 0n;
      if (depletionMonth === null) depletionMonth = m;
    }
    curve.push({
      month: m,
      remainingUsdg: rem,
      monthlyOutflowUsdg: grossMonthlyBurn,
      inflowUsdg: monthlyInflowUsdg,
    });
  }

  const runwayMonths =
    monthlyNetBurnUsdg <= 0n
      ? Number.POSITIVE_INFINITY
      : Number((totalLiquidUsdg * 100n) / monthlyNetBurnUsdg) / 100;

  let alertLevel: AlertLevel = "OK";
  if (runwayMonths < 3) {
    alertLevel = "CRITICAL";
  } else if (runwayMonths < 6) {
    alertLevel = "WARN";
  }

  return {
    totalLiquidUsdg,
    monthlyNetBurnUsdg,
    runwayMonths,
    alertLevel,
    depletionMonth,
    curve,
  };
}

export function simulateMonteCarloRunway(
  buckets: readonly BucketState[],
  monthlyInflowUsdg: bigint = 0n,
  options: MonteCarloOptions = {}
): MonteCarloReport {
  const simulations = options.simulations ?? 500;
  const horizonMonths = options.horizonMonths ?? 24;
  const burnVolatilityPct = options.burnVolatilityPct ?? 10;
  const inflowVolatilityPct = options.inflowVolatilityPct ?? 15;
  const seed = options.seed ?? 20270208;
  const freezeShockProbPerMonth = options.freezeShockProbPerMonth ?? 0;
  const freezeHaircutPct = options.freezeHaircutPct ?? 0;
  const shockDrawdownPct = options.shockDrawdownPct ?? 0;
  const shockMonth = options.shockMonth ?? 0;

  if (!Number.isInteger(simulations) || simulations <= 0 || simulations > 5000) {
    throw new Error("simulations must be an integer in 1..5000");
  }
  if (!Number.isInteger(horizonMonths) || horizonMonths <= 0 || horizonMonths > 120) {
    throw new Error("horizonMonths must be an integer in 1..120");
  }
  if (monthlyInflowUsdg < 0n) {
    throw new Error("monthlyInflowUsdg must be non-negative");
  }
  for (const b of buckets) {
    if (b.balanceUsdg < 0n || b.monthlyBurnUsdg < 0n) {
      throw new Error(`Negative balance or burn in bucket ${b.name}`);
    }
  }
  assertFiniteInRange(burnVolatilityPct, "burnVolatilityPct", 0, 100);
  assertFiniteInRange(inflowVolatilityPct, "inflowVolatilityPct", 0, 100);
  assertFiniteInRange(freezeShockProbPerMonth, "freezeShockProbPerMonth", 0, 1);
  assertFiniteInRange(freezeHaircutPct, "freezeHaircutPct", 0, 100);
  assertFiniteInRange(shockDrawdownPct, "shockDrawdownPct", 0, 100);
  if (shockDrawdownPct > 0 && (!Number.isInteger(shockMonth) || shockMonth < 1 || shockMonth > horizonMonths)) {
    throw new Error("shockMonth must be an integer in 1..horizonMonths when shockDrawdownPct > 0");
  }

  const startLiquid = buckets.reduce((acc, b) => acc + b.balanceUsdg, 0n);
  const baseBurn = buckets.reduce((acc, b) => acc + b.monthlyBurnUsdg, 0n);
  const rng = createSeededRng(seed);

  const runways: number[] = [];
  const endings: bigint[] = [];
  const monthlyMatrix: bigint[][] = Array.from({ length: horizonMonths }, () => []);
  let depletedCount = 0;
  let totalMaxDrawdownBps = 0;

  const shockBps = BigInt(Math.round(shockDrawdownPct * 100));
  const freezeBps = BigInt(Math.round(freezeHaircutPct * 100));

  for (let s = 0; s < simulations; s++) {
    let rem = startLiquid;
    let peak = startLiquid;
    let maxDrawdownBps = 0;
    let depletedAt: number | null = null;

    for (let m = 1; m <= horizonMonths; m++) {
      if (shockDrawdownPct > 0 && m === shockMonth && rem > 0n) {
        rem -= (rem * shockBps) / 10_000n;
      }
      if (freezeShockProbPerMonth > 0 && freezeBps > 0n && rem > 0n && rng() < freezeShockProbPerMonth) {
        rem -= (rem * freezeBps) / 10_000n;
      }

      const burnMultBps = BigInt(
        Math.max(0, Math.round(10_000 + (rng() * 2 - 1) * burnVolatilityPct * 100))
      );
      const inflowMultBps = BigInt(
        Math.max(0, Math.round(10_000 + (rng() * 2 - 1) * inflowVolatilityPct * 100))
      );

      const mBurn = (baseBurn * burnMultBps) / 10_000n;
      const mInflow = (monthlyInflowUsdg * inflowMultBps) / 10_000n;

      rem += mInflow;
      if (rem > mBurn) {
        rem -= mBurn;
      } else {
        rem = 0n;
        if (depletedAt === null) depletedAt = m;
      }

      monthlyMatrix[m - 1]!.push(rem);

      if (rem > peak) peak = rem;
      if (peak > 0n) {
        const ddBps = Number(((peak - rem) * 10_000n) / peak);
        if (ddBps > maxDrawdownBps) maxDrawdownBps = ddBps;
      }
    }

    if (depletedAt !== null) {
      depletedCount++;
      runways.push(depletedAt);
    } else {
      runways.push(horizonMonths + 1);
    }
    endings.push(rem);
    totalMaxDrawdownBps += maxDrawdownBps;
  }

  runways.sort((a, b) => a - b);
  endings.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

  const pctNum = (arr: number[], p: number): number => {
    const idx = Math.min(arr.length - 1, Math.max(0, Math.floor((arr.length - 1) * p)));
    return arr[idx] ?? 0;
  };
  const pctBig = (arr: bigint[], p: number): bigint => {
    const idx = Math.min(arr.length - 1, Math.max(0, Math.floor((arr.length - 1) * p)));
    return arr[idx] ?? 0n;
  };

  const monthlyBands: MonteCarloBandPoint[] = monthlyMatrix.map((col, idx) => {
    col.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    return {
      month: idx + 1,
      p10Usdg: pctBig(col, 0.1),
      p50Usdg: pctBig(col, 0.5),
      p90Usdg: pctBig(col, 0.9),
    };
  });

  return {
    seed: seed >>> 0,
    simulations,
    horizonMonths,
    p10RunwayMonths: pctNum(runways, 0.1),
    p50RunwayMonths: pctNum(runways, 0.5),
    p90RunwayMonths: pctNum(runways, 0.9),
    p10EndingUsdg: pctBig(endings, 0.1),
    p50EndingUsdg: pctBig(endings, 0.5),
    p90EndingUsdg: pctBig(endings, 0.9),
    depletionProbabilityPct: Number(((depletedCount / simulations) * 100).toFixed(2)),
    avgMaxDrawdownBps: Math.round(totalMaxDrawdownBps / simulations),
    monthlyBands,
  };
}

export function simulateFrozenHaircut(
  lpAssetsUsdg: bigint,
  totalShares: bigint,
  bucketAndQuarantineReservedUsdg: bigint,
  frozenPct: number,
  wipeLossPct = 0
): FrozenHaircutResult {
  if (lpAssetsUsdg < 0n || totalShares < 0n || bucketAndQuarantineReservedUsdg < 0n) {
    throw new Error("Negative input to simulateFrozenHaircut");
  }
  assertFiniteInRange(frozenPct, "frozenPct", 0, 100);
  assertFiniteInRange(wipeLossPct, "wipeLossPct", 0, 100);

  const totalPoolUsdg = lpAssetsUsdg + bucketAndQuarantineReservedUsdg;
  const frozenBps = BigInt(Math.round(frozenPct * 100));
  const wipeBps = BigInt(Math.round(wipeLossPct * 100));

  // Case 1: Frozen LP shares are quarantined cleanly inside the vault (0% vault seizure).
  const frozenLpAssets = (lpAssetsUsdg * frozenBps) / 10_000n;
  const quarantinedShares = convertToShares(frozenLpAssets, lpAssetsUsdg, totalShares);
  const quarantinedAssets = convertToAssets(quarantinedShares, lpAssetsUsdg, totalShares);
  const remainingLpShares = totalShares >= quarantinedShares ? totalShares - quarantinedShares : 0n;

  // Case 2: Regulatory wipe executed directly against vault balance (extreme Paxos seizure scenario).
  const wipedLossUsdg = (totalPoolUsdg * wipeBps) / 10_000n;
  const postWipeBalance = totalPoolUsdg >= wipedLossUsdg ? totalPoolUsdg - wipedLossUsdg : 0n;
  const reservedLiabilitiesUsdg = bucketAndQuarantineReservedUsdg + quarantinedAssets;
  const shortfallUsdg =
    reservedLiabilitiesUsdg > postWipeBalance ? reservedLiabilitiesUsdg - postWipeBalance : 0n;
  const healthyRemainingUsdg =
    postWipeBalance > reservedLiabilitiesUsdg ? postWipeBalance - reservedLiabilitiesUsdg : 0n;
  const solvencyHealthy = postWipeBalance >= reservedLiabilitiesUsdg;
  const healthyLpSharePriceMicro = convertToAssets(
    USDG_UNIT,
    healthyRemainingUsdg,
    remainingLpShares
  );

  return {
    totalPoolUsdg,
    frozenUsdg: quarantinedAssets,
    quarantinedUsdg: quarantinedAssets,
    wipedLossUsdg,
    healthyRemainingUsdg,
    reservedLiabilitiesUsdg,
    shortfallUsdg,
    solvencyHealthy,
    healthyLpSharePriceMicro,
  };
}

export function computeEscrowVestedAt(
  linearUsdg: bigint,
  startUnix: number,
  cliffUnix: number,
  endUnix: number,
  atUnix: number
): bigint {
  if (linearUsdg < 0n) {
    throw new Error("linearUsdg must be non-negative");
  }
  if (
    !Number.isFinite(startUnix) ||
    !Number.isFinite(cliffUnix) ||
    !Number.isFinite(endUnix) ||
    !Number.isFinite(atUnix)
  ) {
    throw new Error("Escrow timestamps must be finite");
  }
  if (endUnix <= startUnix || cliffUnix < startUnix || cliffUnix > endUnix) {
    throw new Error("Invalid escrow schedule timestamps");
  }
  if (linearUsdg === 0n || atUnix < cliffUnix || atUnix <= startUnix) {
    return 0n;
  }
  if (atUnix >= endUnix) {
    return linearUsdg;
  }
  const elapsed = BigInt(Math.floor(atUnix - startUnix));
  const duration = BigInt(Math.floor(endUnix - startUnix));
  return (linearUsdg * elapsed) / duration;
}

export function computeLiquidityStressCurve(
  lpAssetsUsdg: bigint,
  totalShares: bigint,
  quarantinedAlreadyUsdg: bigint = 0n,
  shocksPct: readonly number[] = [0, 10, 25, 40, 60, 80]
): StressPoint[] {
  if (lpAssetsUsdg < 0n || totalShares < 0n || quarantinedAlreadyUsdg < 0n) {
    throw new Error("Negative stress input");
  }
  return shocksPct.map((shockPct) => {
    assertFiniteInRange(shockPct, "shockPct", 0, 100);
    const shockAssets = (lpAssetsUsdg * BigInt(Math.round(shockPct * 100))) / 10_000n;
    const burnShares = convertToShares(shockAssets, lpAssetsUsdg, totalShares);
    const redeemedExact = convertToAssets(burnShares, lpAssetsUsdg, totalShares);
    const remaining = lpAssetsUsdg >= redeemedExact ? lpAssetsUsdg - redeemedExact : 0n;
    const remainingShares = totalShares >= burnShares ? totalShares - burnShares : 0n;

    const totalBase = lpAssetsUsdg + quarantinedAlreadyUsdg;
    const coverageRatioBps =
      totalBase === 0n ? 10_000 : Number((remaining * 10_000n) / totalBase);

    const sharePriceMicro = convertToAssets(USDG_UNIT, remaining, remainingShares);

    return {
      shockPct,
      redeemOrFreezeUsdg: redeemedExact,
      healthyRemainingUsdg: remaining,
      coverageRatioBps,
      sharePriceMicro,
    };
  });
}

export function evaluateBurnAlerts(
  buckets: readonly BucketState[],
  epochDaysElapsed: number
): BurnAlert[] {
  if (!Number.isFinite(epochDaysElapsed) || epochDaysElapsed < 0) {
    throw new Error(`Invalid epochDaysElapsed: ${epochDaysElapsed}`);
  }
  const safeDays = Math.max(epochDaysElapsed, 1);
  return buckets.map((b) => {
    if (b.epochCapUsdg < 0n || b.epochSpentUsdg < 0n) {
      throw new Error(`Negative epoch metric in bucket ${b.name}`);
    }
    if (!Number.isFinite(b.epochDurationDays) || b.epochDurationDays <= 0) {
      throw new Error(`Invalid epochDurationDays in bucket ${b.name}`);
    }
    if (b.epochCapUsdg === 0n) {
      return {
        bucket: b.name,
        utilizationBps: 0,
        projectedEpochSpendUsdg: 0n,
        level: "OK",
        message: `${b.name} has no epoch cap configured (bounded by balance).`,
      };
    }
    const utilizationBps = Number((b.epochSpentUsdg * 10_000n) / b.epochCapUsdg);
    const projectedEpochSpendUsdg =
      (b.epochSpentUsdg * BigInt(Math.round(b.epochDurationDays * 100))) /
      BigInt(Math.round(safeDays * 100));

    let level: AlertLevel = "OK";
    let message = `${b.name} burn pace is within policy.`;

    if (b.epochSpentUsdg >= b.epochCapUsdg) {
      level = "CAP_BREACH";
      message = `${b.name} exhausted ${utilizationBps / 100}% of epoch cap.`;
    } else if (projectedEpochSpendUsdg > b.epochCapUsdg) {
      level = "CRITICAL";
      message = `${b.name} pace projects ${formatUsdg(projectedEpochSpendUsdg)} vs cap ${formatUsdg(b.epochCapUsdg)}.`;
    } else if (utilizationBps >= 7500) {
      level = "WARN";
      message = `${b.name} reached ${(utilizationBps / 100).toFixed(1)}% of epoch cap.`;
    }

    return { bucket: b.name, utilizationBps, projectedEpochSpendUsdg, level, message };
  });
}

const ETH_ADDR_RE = /^0x[0-9a-fA-F]{40}$/;

export function buildEscrowScheduleJson(input: EscrowScheduleInput): EscrowScheduleOutput {
  if (!ETH_ADDR_RE.test(input.funder) || !ETH_ADDR_RE.test(input.recipient) || !ETH_ADDR_RE.test(input.arbiter)) {
    throw new Error("Invalid EVM address in escrow schedule");
  }
  if (
    !Number.isFinite(input.startUnix) ||
    !Number.isFinite(input.cliffDays) ||
    !Number.isFinite(input.durationDays) ||
    input.durationDays <= 0 ||
    input.cliffDays < 0 ||
    input.cliffDays > input.durationDays
  ) {
    throw new Error("Invalid cliff/duration schedule");
  }
  if (input.linearUsdg < 0n) {
    throw new Error("linearUsdg must be non-negative");
  }
  if (input.milestones.length > 16) {
    throw new Error("Escrow supports at most 16 milestones");
  }
  const milestoneSum = input.milestones.reduce((acc, m) => {
    if (m.amountUsdg <= 0n) throw new Error(`Milestone "${m.title}" must be > 0`);
    return acc + m.amountUsdg;
  }, 0n);
  const total = input.linearUsdg + milestoneSum;
  if (total <= 0n) throw new Error("Total escrow deposit must be > 0");

  const startTime = Math.floor(input.startUnix);
  const cliffTime = startTime + Math.floor(input.cliffDays * 86_400);
  const endTime = startTime + Math.floor(input.durationDays * 86_400);

  return {
    schemaVersion: "pulsevault.escrow.v1",
    chainId: input.chainId,
    token: "USDG",
    decimals: 6,
    funder: input.funder,
    recipient: input.recipient,
    arbiter: input.arbiter,
    startTime,
    cliffTime,
    endTime,
    linearAmount: input.linearUsdg.toString(),
    milestoneAmounts: input.milestones.map((m) => m.amountUsdg.toString()),
    milestoneTitles: input.milestones.map((m) => m.title),
    totalDeposit: total.toString(),
    solvencyCheck: BigInt(input.linearUsdg) + milestoneSum === total,
  };
}
