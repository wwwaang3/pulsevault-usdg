import assert from "node:assert/strict";
import test from "node:test";
import {
  buildEscrowScheduleJson,
  CHAIN_PROFILES,
  computeEscrowVestedAt,
  computeLiquidityStressCurve,
  convertToAssets,
  convertToShares,
  createSeededRng,
  evaluateBurnAlerts,
  formatUsdg,
  parseUsdg,
  simulateFrozenHaircut,
  simulateMonteCarloRunway,
  simulateRunway,
  type BucketState,
} from "./risk.js";

const BASE_BUCKETS: BucketState[] = [
  {
    name: "PAYROLL",
    balanceUsdg: parseUsdg("180000"),
    epochCapUsdg: parseUsdg("100000"),
    epochSpentUsdg: parseUsdg("60000"),
    monthlyBurnUsdg: parseUsdg("45000"),
    epochDurationDays: 30,
  },
  {
    name: "GRANTS",
    balanceUsdg: parseUsdg("240000"),
    epochCapUsdg: parseUsdg("150000"),
    epochSpentUsdg: parseUsdg("120000"),
    monthlyBurnUsdg: parseUsdg("30000"),
    epochDurationDays: 30,
  },
  {
    name: "OPS",
    balanceUsdg: parseUsdg("60000"),
    epochCapUsdg: parseUsdg("30000"),
    epochSpentUsdg: parseUsdg("30000"),
    monthlyBurnUsdg: parseUsdg("15000"),
    epochDurationDays: 30,
  },
  {
    name: "RESERVE",
    balanceUsdg: parseUsdg("120000"),
    epochCapUsdg: 0n,
    epochSpentUsdg: 0n,
    monthlyBurnUsdg: 0n,
    epochDurationDays: 30,
  },
];

test("parseUsdg and formatUsdg preserve 6-decimal precision", () => {
  assert.equal(parseUsdg("12345.678901"), 12_345_678_901n);
  assert.equal(formatUsdg(parseUsdg("12345.67"), 2), "12,345.67");
  assert.throws(() => parseUsdg("1.1234567"));
  assert.throws(() => parseUsdg("-5"));
});

test("ERC-4626 virtual-offset math prevents rounding theft under donation attack", () => {
  const lpAfterDonation = 500_000_000_001n; // 1 micro-USDG (0.000001 USDG) + 500k USDG donation
  const totalShares = 1n;
  const victimDeposit = parseUsdg("100000");
  const shares = convertToShares(victimDeposit, lpAfterDonation, totalShares);
  const out = convertToAssets(shares, lpAfterDonation + victimDeposit, totalShares + shares);
  assert.ok(shares > 0n);
  assert.ok(out <= victimDeposit);
  assert.ok(out >= victimDeposit - parseUsdg("1"));
});

test("simulateRunway computes exact runway, depletion month, and alert tiers", () => {
  const report = simulateRunway(BASE_BUCKETS, parseUsdg("10000"), 12);
  assert.equal(report.totalLiquidUsdg, parseUsdg("600000"));
  assert.equal(report.monthlyNetBurnUsdg, parseUsdg("80000"));
  assert.equal(report.runwayMonths, 7.5);
  assert.equal(report.alertLevel, "OK");
  assert.equal(report.depletionMonth, 8);

  const critical = simulateRunway(
    [{ ...BASE_BUCKETS[0]!, balanceUsdg: parseUsdg("80000"), monthlyBurnUsdg: parseUsdg("40000") }],
    0n,
    6
  );
  assert.equal(critical.alertLevel, "CRITICAL");
  assert.equal(critical.depletionMonth, 2);

  const sustainable = simulateRunway(BASE_BUCKETS, parseUsdg("100000"), 12);
  assert.equal(sustainable.runwayMonths, Number.POSITIVE_INFINITY);
  assert.equal(sustainable.alertLevel, "OK");
  assert.equal(sustainable.depletionMonth, null);
});

test("computeLiquidityStressCurve preserves share peg across freeze/redemption shocks", () => {
  const lp = parseUsdg("1000000");
  const shares = parseUsdg("1000000");
  const curve = computeLiquidityStressCurve(lp, shares, parseUsdg("100000"), [0, 25, 50, 80]);
  assert.equal(curve.length, 4);
  assert.equal(curve[0]!.healthyRemainingUsdg, lp);
  assert.equal(curve[1]!.redeemOrFreezeUsdg, parseUsdg("250000"));
  for (const pt of curve) {
    assert.equal(pt.sharePriceMicro, parseUsdg("1"));
  }
  assert.ok(curve[3]!.coverageRatioBps < curve[0]!.coverageRatioBps);
});

test("evaluateBurnAlerts flags cap breach, pace spike, warn, and healthy buckets", () => {
  const alerts = evaluateBurnAlerts(BASE_BUCKETS, 10);
  const byName = new Map(alerts.map((a) => [a.bucket, a]));
  assert.equal(byName.get("PAYROLL")?.level, "CRITICAL"); // 60k in 10d -> 180k vs 100k cap
  assert.equal(byName.get("GRANTS")?.level, "CRITICAL"); // 120k in 10d -> 360k vs 150k cap
  assert.equal(byName.get("OPS")?.level, "CAP_BREACH"); // 30k / 30k spent
  assert.equal(byName.get("RESERVE")?.level, "OK"); // unlimited
});

test("buildEscrowScheduleJson produces deterministic Solidity calldata payload", () => {
  const sched = buildEscrowScheduleJson({
    funder: "0x1111111111111111111111111111111111111111",
    recipient: "0x2222222222222222222222222222222222222222",
    arbiter: "0x3333333333333333333333333333333333333333",
    chainId: 46630,
    linearUsdg: parseUsdg("60000"),
    milestones: [
      { title: "M1 Testnet Deployment", amountUsdg: parseUsdg("20000") },
      { title: "M2 Security Audit", amountUsdg: parseUsdg("20000") },
    ],
    startUnix: 1800000000,
    cliffDays: 14,
    durationDays: 90,
  });
  assert.equal(sched.totalDeposit, parseUsdg("100000").toString());
  assert.equal(sched.cliffTime, 1800000000 + 14 * 86_400);
  assert.equal(sched.endTime, 1800000000 + 90 * 86_400);
  assert.equal(sched.solvencyCheck, true);
  assert.equal(sched.milestoneAmounts.length, 2);
});

test("CHAIN_PROFILES match official Arbitrum and Robinhood Chain IDs", () => {
  const ids = new Set(CHAIN_PROFILES.map((c) => c.chainId));
  assert.deepEqual(ids, new Set([42161, 421614, 4663, 46630]));
});

test("createSeededRng is deterministic and bounded in [0, 1)", () => {
  const a = createSeededRng(42);
  const b = createSeededRng(42);
  for (let i = 0; i < 20; i++) {
    const va = a();
    assert.equal(va, b());
    assert.ok(va >= 0 && va < 1);
  }
  assert.throws(() => createSeededRng(Number.NaN));
});

test("simulateMonteCarloRunway is reproducible for identical seeds", () => {
  const r1 = simulateMonteCarloRunway(BASE_BUCKETS, parseUsdg("10000"), {
    simulations: 200,
    horizonMonths: 18,
    burnVolatilityPct: 20,
    inflowVolatilityPct: 25,
    seed: 1337,
  });
  const r2 = simulateMonteCarloRunway(BASE_BUCKETS, parseUsdg("10000"), {
    simulations: 200,
    horizonMonths: 18,
    burnVolatilityPct: 20,
    inflowVolatilityPct: 25,
    seed: 1337,
  });
  assert.deepEqual(r1, r2);
  assert.ok(r1.p10RunwayMonths <= r1.p50RunwayMonths);
  assert.ok(r1.p50RunwayMonths <= r1.p90RunwayMonths);
  assert.equal(r1.monthlyBands.length, 18);
  for (const band of r1.monthlyBands) {
    assert.ok(band.p10Usdg <= band.p50Usdg);
    assert.ok(band.p50Usdg <= band.p90Usdg);
  }
  const finalBand = r1.monthlyBands[r1.monthlyBands.length - 1]!;
  assert.equal(finalBand.p10Usdg, r1.p10EndingUsdg);
  assert.equal(finalBand.p50Usdg, r1.p50EndingUsdg);
  assert.equal(finalBand.p90Usdg, r1.p90EndingUsdg);
});

test("simulateMonteCarloRunway zero volatility matches deterministic depletion month", () => {
  const mc = simulateMonteCarloRunway(BASE_BUCKETS, parseUsdg("10000"), {
    simulations: 50,
    horizonMonths: 12,
    burnVolatilityPct: 0,
    inflowVolatilityPct: 0,
    seed: 99,
  });
  assert.equal(mc.p10RunwayMonths, 8);
  assert.equal(mc.p50RunwayMonths, 8);
  assert.equal(mc.p90RunwayMonths, 8);
  assert.equal(mc.depletionProbabilityPct, 100);
  assert.equal(mc.p50EndingUsdg, 0n);
});

test("simulateMonteCarloRunway shock drawdown shortens runway and raises drawdown bps", () => {
  const base = simulateMonteCarloRunway(BASE_BUCKETS, parseUsdg("85000"), {
    simulations: 250,
    horizonMonths: 12,
    burnVolatilityPct: 5,
    inflowVolatilityPct: 5,
    seed: 777,
  });
  const shocked = simulateMonteCarloRunway(BASE_BUCKETS, parseUsdg("85000"), {
    simulations: 250,
    horizonMonths: 12,
    burnVolatilityPct: 5,
    inflowVolatilityPct: 5,
    shockDrawdownPct: 45,
    shockMonth: 2,
    seed: 777,
  });
  assert.ok(shocked.p50EndingUsdg < base.p50EndingUsdg);
  assert.ok(shocked.avgMaxDrawdownBps > base.avgMaxDrawdownBps);
  assert.ok(shocked.depletionProbabilityPct >= base.depletionProbabilityPct);
});

test("simulateMonteCarloRunway freeze-shock events degrade ending treasury balances", () => {
  const calm = simulateMonteCarloRunway(BASE_BUCKETS, parseUsdg("95000"), {
    simulations: 200,
    horizonMonths: 12,
    burnVolatilityPct: 5,
    inflowVolatilityPct: 5,
    seed: 2027,
  });
  const frozen = simulateMonteCarloRunway(BASE_BUCKETS, parseUsdg("95000"), {
    simulations: 200,
    horizonMonths: 12,
    burnVolatilityPct: 5,
    inflowVolatilityPct: 5,
    freezeShockProbPerMonth: 0.25,
    freezeHaircutPct: 20,
    seed: 2027,
  });
  assert.ok(frozen.p50EndingUsdg < calm.p50EndingUsdg);
  assert.ok(frozen.avgMaxDrawdownBps > calm.avgMaxDrawdownBps);
});

test("simulateMonteCarloRunway rejects NaN, negative, and out-of-range parameters", () => {
  assert.throws(() => simulateMonteCarloRunway(BASE_BUCKETS, -1n));
  assert.throws(() => simulateMonteCarloRunway(BASE_BUCKETS, 0n, { simulations: 0 }));
  assert.throws(() => simulateMonteCarloRunway(BASE_BUCKETS, 0n, { simulations: 6000 }));
  assert.throws(() => simulateMonteCarloRunway(BASE_BUCKETS, 0n, { horizonMonths: 121 }));
  assert.throws(() => simulateMonteCarloRunway(BASE_BUCKETS, 0n, { burnVolatilityPct: Number.NaN }));
  assert.throws(() => simulateMonteCarloRunway(BASE_BUCKETS, 0n, { freezeShockProbPerMonth: 1.5 }));
  assert.throws(() => simulateMonteCarloRunway(BASE_BUCKETS, 0n, { shockDrawdownPct: 20, shockMonth: 0 }));
});

test("simulateFrozenHaircut preserves 1.000000 peg under quarantine-only freeze", () => {
  const res = simulateFrozenHaircut(parseUsdg("500000"), parseUsdg("500000"), parseUsdg("200000"), 30, 0);
  assert.equal(res.solvencyHealthy, true);
  assert.equal(res.shortfallUsdg, 0n);
  assert.equal(res.quarantinedUsdg, parseUsdg("150000"));
  assert.equal(res.healthyRemainingUsdg, parseUsdg("350000"));
  assert.equal(res.healthyLpSharePriceMicro, parseUsdg("1"));
});

test("simulateFrozenHaircut detects vault shortfall and share depeg under wipe seizure", () => {
  const res = simulateFrozenHaircut(parseUsdg("400000"), parseUsdg("400000"), parseUsdg("300000"), 25, 60);
  assert.equal(res.solvencyHealthy, false);
  assert.equal(res.wipedLossUsdg, parseUsdg("420000"));
  assert.ok(res.shortfallUsdg > 0n);
  assert.equal(res.healthyRemainingUsdg, 0n);
  assert.ok(res.healthyLpSharePriceMicro < parseUsdg("1"));
});

test("simulateFrozenHaircut handles zero pool and rejects invalid percentages", () => {
  const zero = simulateFrozenHaircut(0n, 0n, 0n, 50, 0);
  assert.equal(zero.solvencyHealthy, true);
  assert.equal(zero.healthyLpSharePriceMicro, parseUsdg("1"));
  assert.throws(() => simulateFrozenHaircut(-1n, 0n, 0n, 10));
  assert.throws(() => simulateFrozenHaircut(100n, 100n, 0n, -5));
  assert.throws(() => simulateFrozenHaircut(100n, 100n, 0n, 101));
  assert.throws(() => simulateFrozenHaircut(100n, 100n, 0n, 10, Number.NaN));
});

test("computeEscrowVestedAt enforces exact cliff and end boundaries", () => {
  const t0 = 1_800_000_000;
  const cliff = t0 + 10 * 86_400;
  const end = t0 + 100 * 86_400;
  const lin = parseUsdg("100000");

  assert.equal(computeEscrowVestedAt(lin, t0, cliff, end, t0), 0n);
  assert.equal(computeEscrowVestedAt(lin, t0, cliff, end, cliff - 1), 0n);
  assert.equal(computeEscrowVestedAt(lin, t0, cliff, end, cliff), parseUsdg("10000"));
  assert.equal(computeEscrowVestedAt(lin, t0, cliff, end, t0 + 50 * 86_400), parseUsdg("50000"));
  assert.equal(computeEscrowVestedAt(lin, t0, cliff, end, end), lin);
  assert.equal(computeEscrowVestedAt(lin, t0, cliff, end, end + 86_400), lin);
  // Full-cliff stream (cliff == end)
  assert.equal(computeEscrowVestedAt(lin, t0, end, end, end - 1), 0n);
  assert.equal(computeEscrowVestedAt(lin, t0, end, end, end), lin);
});

test("computeEscrowVestedAt rejects invalid timestamps and negative linearUsdg", () => {
  assert.throws(() => computeEscrowVestedAt(-1n, 10, 10, 20, 15));
  assert.throws(() => computeEscrowVestedAt(100n, 10, 10, 10, 10)); // zero duration
  assert.throws(() => computeEscrowVestedAt(100n, 20, 10, 30, 25)); // cliff < start
  assert.throws(() => computeEscrowVestedAt(100n, 10, 40, 30, 25)); // cliff > end
  assert.throws(() => computeEscrowVestedAt(100n, 10, 10, 30, Number.NaN));
});

test("formatUsdg handles negative values and clamps fractionDigits", () => {
  assert.equal(formatUsdg(-parseUsdg("1234.567890"), 2), "-1,234.56");
  assert.equal(formatUsdg(parseUsdg("1234.567890"), 0), "1,234");
  assert.equal(formatUsdg(parseUsdg("1234.567890"), 10), "1,234.567890");
});

test("convertToShares and convertToAssets reject negative inputs", () => {
  assert.throws(() => convertToShares(-1n, 0n, 0n));
  assert.throws(() => convertToShares(1n, -1n, 0n));
  assert.throws(() => convertToAssets(-1n, 0n, 0n));
  assert.throws(() => convertToAssets(1n, 0n, -1n));
});

test("simulateRunway validates boundaries, horizon, and negative inputs", () => {
  const oneMonth = simulateRunway(
    [{ ...BASE_BUCKETS[0]!, balanceUsdg: parseUsdg("45000"), monthlyBurnUsdg: parseUsdg("45000") }],
    0n,
    1
  );
  assert.equal(oneMonth.depletionMonth, 1);
  assert.equal(oneMonth.curve[0]?.remainingUsdg, 0n);

  const warn = simulateRunway(
    [{ ...BASE_BUCKETS[0]!, balanceUsdg: parseUsdg("180000"), monthlyBurnUsdg: parseUsdg("45000") }],
    0n,
    12
  );
  assert.equal(warn.alertLevel, "WARN"); // 4.0 mo

  assert.throws(() => simulateRunway(BASE_BUCKETS, 0n, 0));
  assert.throws(() => simulateRunway(BASE_BUCKETS, 0n, 121));
  assert.throws(() => simulateRunway(BASE_BUCKETS, 0n, 12.5));
  assert.throws(() => simulateRunway(BASE_BUCKETS, -5n, 12));
  assert.throws(() =>
    simulateRunway([{ ...BASE_BUCKETS[0]!, balanceUsdg: -1n }], 0n, 12)
  );
});

test("computeLiquidityStressCurve handles zero pool and rejects NaN shocks", () => {
  const empty = computeLiquidityStressCurve(0n, 0n, 0n, [0, 50, 100]);
  assert.equal(empty.length, 3);
  for (const pt of empty) {
    assert.equal(pt.coverageRatioBps, 10_000);
    assert.equal(pt.sharePriceMicro, parseUsdg("1"));
  }
  assert.throws(() => computeLiquidityStressCurve(100n, 100n, 0n, [Number.NaN]));
  assert.throws(() => computeLiquidityStressCurve(100n, 100n, 0n, [105]));
  assert.throws(() => computeLiquidityStressCurve(100n, 100n, 0n, [-1]));
});

test("evaluateBurnAlerts triggers WARN tier, clamps day 0, and rejects NaN", () => {
  const warnBucket: BucketState = {
    name: "PAYROLL",
    balanceUsdg: parseUsdg("200000"),
    epochCapUsdg: parseUsdg("100000"),
    epochSpentUsdg: parseUsdg("80000"),
    monthlyBurnUsdg: parseUsdg("40000"),
    epochDurationDays: 30,
  };
  const alerts = evaluateBurnAlerts([warnBucket], 28);
  assert.equal(alerts[0]?.level, "WARN");
  assert.equal(alerts[0]?.utilizationBps, 8000);

  const dayZero = evaluateBurnAlerts([warnBucket], 0);
  assert.equal(dayZero[0]?.level, "CRITICAL"); // clamped to 1 day -> huge projected pace

  assert.throws(() => evaluateBurnAlerts([warnBucket], Number.NaN));
  assert.throws(() => evaluateBurnAlerts([warnBucket], -3));
  assert.throws(() => evaluateBurnAlerts([{ ...warnBucket, epochDurationDays: 0 }], 5));
});

test("buildEscrowScheduleJson rejects invalid addresses, milestones, and schedules", () => {
  const base = {
    funder: "0x1111111111111111111111111111111111111111",
    recipient: "0x2222222222222222222222222222222222222222",
    arbiter: "0x3333333333333333333333333333333333333333",
    chainId: 421614,
    linearUsdg: parseUsdg("10000"),
    milestones: [],
    startUnix: 1_800_000_000,
    cliffDays: 7,
    durationDays: 30,
  };
  assert.throws(() => buildEscrowScheduleJson({ ...base, funder: "0xbad" }));
  assert.throws(() => buildEscrowScheduleJson({ ...base, cliffDays: 31 }));
  assert.throws(() => buildEscrowScheduleJson({ ...base, durationDays: 0 }));
  assert.throws(() => buildEscrowScheduleJson({ ...base, linearUsdg: 0n }));
  assert.throws(() => buildEscrowScheduleJson({ ...base, linearUsdg: -10n }));
  assert.throws(() =>
    buildEscrowScheduleJson({
      ...base,
      milestones: [{ title: "Bad", amountUsdg: 0n }],
    })
  );
  assert.throws(() =>
    buildEscrowScheduleJson({
      ...base,
      milestones: Array.from({ length: 17 }, (_, i) => ({
        title: `M${i + 1}`,
        amountUsdg: parseUsdg("100"),
      })),
    })
  );
});
