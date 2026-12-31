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

export function simulateRunway(
  buckets: readonly BucketState[],
  monthlyInflowUsdg: bigint = 0n,
  horizonMonths = 24
): RunwayReport {
  if (horizonMonths <= 0 || horizonMonths > 120) {
    throw new Error("horizonMonths must be in 1..120");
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
    if (shockPct < 0 || shockPct > 100) {
      throw new Error(`Invalid shockPct: ${shockPct}`);
    }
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
  const safeDays = Math.max(epochDaysElapsed, 1);
  return buckets.map((b) => {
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
  if (input.durationDays <= 0 || input.cliffDays < 0 || input.cliffDays > input.durationDays) {
    throw new Error("Invalid cliff/duration schedule");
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
