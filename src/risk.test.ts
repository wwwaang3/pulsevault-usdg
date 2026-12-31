import assert from "node:assert/strict";
import test from "node:test";
import {
  buildEscrowScheduleJson,
  CHAIN_PROFILES,
  computeLiquidityStressCurve,
  convertToAssets,
  convertToShares,
  evaluateBurnAlerts,
  formatUsdg,
  parseUsdg,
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
  const lpAfterDonation = 500_000_000_001n; // 1 wei + 500k USDG donation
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
