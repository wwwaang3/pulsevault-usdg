import { simulateMonteCarloRunway, USDG_UNIT, CHAIN_PROFILES } from "./risk.js";

const UNIT = Number(USDG_UNIT);

  const EMBEDDED_TELEMETRY = {
    verifiedAt: "2026-12-31T14:48:18.642Z",
    networks: [
      {
        key: "arbitrumSepolia",
        name: "Arbitrum Sepolia",
        status: "LIVE",
        isTestnet: true,
        rpcUrl: "https://sepolia-rollup.arbitrum.io/rpc",
        explorerUrl: "https://sepolia.arbiscan.io",
        chainId: 421614,
        blockNumber: 342844891,
        gasPriceGwei: 0.020226,
        latencyMs: 5608,
        usdg: {
          address: "0xFFC95faa3d63Cde504a05B567C600B78C0b41892",
          codeBytes: 170,
          live: true,
          symbol: "USDG",
          decimals: 6,
          totalSupplyFormatted: "981,906.27",
        },
      },
      {
        key: "robinhoodTestnet",
        name: "Robinhood Chain Testnet",
        status: "LIVE",
        isTestnet: true,
        rpcUrl: "https://rpc.testnet.chain.robinhood.com",
        explorerUrl: "https://explorer.testnet.chain.robinhood.com",
        chainId: 46630,
        blockNumber: 170928530,
        gasPriceGwei: 0.01,
        latencyMs: 5990,
        usdg: null,
      },
      {
        key: "arbitrumOne",
        name: "Arbitrum One",
        status: "LIVE",
        isTestnet: false,
        rpcUrl: "https://arb1.arbitrum.io/rpc",
        explorerUrl: "https://arbiscan.io",
        chainId: 42161,
        blockNumber: 538384563,
        gasPriceGwei: 0.020066,
        latencyMs: 6062,
        usdg: {
          address: "0x004B506865409877C9fA29bfb1ebA929984B9bbC",
          codeBytes: 170,
          live: true,
          symbol: "USDG",
          decimals: 6,
          totalSupplyFormatted: "74,466,871.42",
        },
      },
      {
        key: "robinhoodMainnet",
        name: "Robinhood Chain Mainnet",
        status: "LIVE",
        isTestnet: false,
        rpcUrl: "https://rpc.mainnet.chain.robinhood.com",
        explorerUrl: "https://robinhoodchain.blockscout.com",
        chainId: 4663,
        blockNumber: 150547314,
        gasPriceGwei: 0.020054,
        latencyMs: 6256,
        usdg: {
          address: "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168",
          codeBytes: 170,
          live: true,
          symbol: "USDG",
          decimals: 6,
          totalSupplyFormatted: "528,850,108.15",
        },
      },
    ],
  };

  const fmtUsd = (n, decimals = 0) =>
    "$" +
    Number(n).toLocaleString("en-US", {
      minimumFractionDigits: decimals,
      maximumFractionDigits: decimals,
    });

  const shortAddr = (a) => (a ? `${a.slice(0, 6)}…${a.slice(-4)}` : "—");

  // --- Tab Switching ---
  const tabs = Array.from(document.querySelectorAll(".tab"));
  const panels = Array.from(document.querySelectorAll(".panel"));
  function switchTab(name) {
    tabs.forEach((t) => {
      const active = t.dataset.tab === name;
      t.classList.toggle("active", active);
      t.setAttribute("aria-selected", active ? "true" : "false");
    });
    panels.forEach((p) => {
      p.classList.toggle("active", p.id === `panel-${name}`);
    });
  }
  tabs.forEach((t) => t.addEventListener("click", () => switchTab(t.dataset.tab)));

  // Expose helper for automated screenshot capture
  window.__switchTab = switchTab;

  // --- TAB 1: Treasury & Runway Studio ---
  const PRESETS = {
    balanced: {
      payroll: 180000, grants: 240000, ops: 60000, reserve: 120000,
      inflow: 10000, epochDay: 14,
      caps: { PAYROLL: 100000, GRANTS: 150000, OPS: 30000, RESERVE: 0 },
      spent: { PAYROLL: 45000, GRANTS: 52000, OPS: 16000, RESERVE: 0 },
      burn: { PAYROLL: 45000, GRANTS: 30000, OPS: 15000, RESERVE: 0 },
    },
    burn: {
      payroll: 150000, grants: 120000, ops: 70000, reserve: 80000,
      inflow: 5000, epochDay: 12,
      caps: { PAYROLL: 120000, GRANTS: 90000, OPS: 45000, RESERVE: 0 },
      spent: { PAYROLL: 78000, GRANTS: 44000, OPS: 29000, RESERVE: 0 },
      burn: { PAYROLL: 85000, GRANTS: 40000, OPS: 30000, RESERVE: 0 },
    },
    sustain: {
      payroll: 220000, grants: 260000, ops: 120000, reserve: 300000,
      inflow: 105000, epochDay: 18,
      caps: { PAYROLL: 120000, GRANTS: 120000, OPS: 50000, RESERVE: 0 },
      spent: { PAYROLL: 48000, GRANTS: 35000, OPS: 18000, RESERVE: 0 },
      burn: { PAYROLL: 45000, GRANTS: 30000, OPS: 15000, RESERVE: 0 },
    },
    breach: {
      payroll: 160000, grants: 180000, ops: 50000, reserve: 90000,
      inflow: 0, epochDay: 10,
      caps: { PAYROLL: 100000, GRANTS: 100000, OPS: 30000, RESERVE: 0 },
      spent: { PAYROLL: 62000, GRANTS: 81000, OPS: 30000, RESERVE: 0 },
      burn: { PAYROLL: 55000, GRANTS: 45000, OPS: 20000, RESERVE: 0 },
    },
  };
  let activePreset = { ...PRESETS.balanced };

  const elPayroll = document.getElementById("b-payroll");
  const elGrants = document.getElementById("b-grants");
  const elOps = document.getElementById("b-ops");
  const elReserve = document.getElementById("b-reserve");
  const elInflow = document.getElementById("in-inflow");
  const elEpochDay = document.getElementById("in-epoch-day");
  const elMcBurnVol = document.getElementById("mc-burn-vol");
  const elMcInflowVol = document.getElementById("mc-inflow-vol");
  const elMcFreezeProb = document.getElementById("mc-freeze-prob");

  const toMicro = (usd) => BigInt(Math.max(0, Math.round(usd))) * USDG_UNIT;
  const fromMicro = (raw) => Number(raw) / Number(USDG_UNIT);
  const fmtCompact = (n) => {
    const abs = Math.abs(n);
    const sign = n < 0 ? "+" : "";
    if (abs >= 1_000_000) return `${sign}$${(abs / 1_000_000).toFixed(2)}M`;
    if (abs >= 1_000) return `${sign}$${Math.round(abs / 1_000)}k`;
    return `${sign}$${Math.round(abs)}`;
  };

  function renderTreasury() {
    const balances = {
      PAYROLL: Math.max(0, Number(elPayroll.value) || 0),
      GRANTS: Math.max(0, Number(elGrants.value) || 0),
      OPS: Math.max(0, Number(elOps.value) || 0),
      RESERVE: Math.max(0, Number(elReserve.value) || 0),
    };
    const inflow = Math.max(0, Number(elInflow.value) || 0);
    const epochDay = Math.min(30, Math.max(1, Number(elEpochDay.value) || 1));
    const burnVol = Number(elMcBurnVol.value) || 0;
    const inflowVol = Number(elMcInflowVol.value) || 0;
    const freezeProbPct = Number(elMcFreezeProb.value) || 0;

    document.getElementById("mc-burn-label").textContent = `±${burnVol}%`;
    document.getElementById("mc-inflow-label").textContent = `±${inflowVol}%`;
    document.getElementById("mc-freeze-label").textContent = `${freezeProbPct}%`;

    const totalLiquid = Object.values(balances).reduce((a, b) => a + b, 0);
    const grossBurn = Object.values(activePreset.burn).reduce((a, b) => a + b, 0);
    const netBurn = grossBurn - inflow;

    const points = [];
    let rem = totalLiquid;
    let depleteMonth = null;
    for (let m = 0; m <= 24; m++) {
      points.push({ m, rem });
      rem = rem + inflow;
      if (rem > grossBurn) {
        rem -= grossBurn;
      } else {
        rem = 0;
        if (depleteMonth === null) depleteMonth = m + 1;
      }
    }

    // Run deterministic seeded Monte Carlo simulation directly via src/risk.ts SDK
    const bucketStates = ["PAYROLL", "GRANTS", "OPS", "RESERVE"].map((name) => ({
      name,
      balanceUsdg: toMicro(balances[name]),
      epochCapUsdg: toMicro(activePreset.caps[name]),
      epochSpentUsdg: toMicro(activePreset.spent[name]),
      monthlyBurnUsdg: toMicro(activePreset.burn[name]),
      epochDurationDays: 30,
    }));
    const mc = simulateMonteCarloRunway(bucketStates, toMicro(inflow), {
      simulations: 500,
      horizonMonths: 24,
      burnVolatilityPct: burnVol,
      inflowVolatilityPct: inflowVol,
      freezeShockProbPerMonth: freezeProbPct / 100,
      freezeHaircutPct: freezeProbPct > 0 ? 10 : 0,
      seed: 20270208,
    });

    const p10Series = [totalLiquid, ...mc.monthlyBands.map((b) => fromMicro(b.p10Usdg))];
    const p50Series = [totalLiquid, ...mc.monthlyBands.map((b) => fromMicro(b.p50Usdg))];
    const p90Series = [totalLiquid, ...mc.monthlyBands.map((b) => fromMicro(b.p90Usdg))];

    const runwayMo = netBurn <= 0 ? Infinity : totalLiquid / netBurn;
    const runwayText = netBurn <= 0 ? "∞ (Net +)" : `${runwayMo.toFixed(1)} mo`;
    let alertTier = "OK";
    let alertCls = "chip-emerald";
    if (runwayMo < 3) {
      alertTier = "CRITICAL";
      alertCls = "chip-red";
    } else if (runwayMo < 6) {
      alertTier = "WARN";
      alertCls = "chip-amber";
    }

    let capBreach = false;
    const barsEl = document.getElementById("bucket-bars");
    barsEl.innerHTML = "";
    ["PAYROLL", "GRANTS", "OPS", "RESERVE"].forEach((name) => {
      const cap = activePreset.caps[name];
      const spent = activePreset.spent[name];
      const pct = cap > 0 ? Math.min(100, (spent / cap) * 100) : 0;
      const projected = cap > 0 ? (spent * 30) / epochDay : 0;
      let status = "OK";
      let cls = "bar-ok";
      let txtCls = "c-green";
      if (cap > 0 && spent >= cap) {
        status = "CAP_BREACH";
        cls = "bar-crit";
        txtCls = "c-red";
        capBreach = true;
      } else if (cap > 0 && projected > cap) {
        status = "PACE_HIGH";
        cls = "bar-crit";
        txtCls = "c-red";
      } else if (pct >= 75) {
        status = "WARN";
        cls = "bar-warn";
        txtCls = "c-amber";
      }

      const row = document.createElement("div");
      row.className = "bucket-row";
      row.innerHTML = `
        <span>${name}</span>
        <div class="bar-track"><div class="bar-fill ${cls}" style="width:${cap > 0 ? pct : 12}%"></div></div>
        <span style="text-align:right">${cap > 0 ? `${fmtUsd(spent)} / ${fmtUsd(cap)}` : `${fmtUsd(balances[name])} (no cap)`}</span>
        <span class="${txtCls}" style="text-align:right">${status}</span>
      `;
      barsEl.appendChild(row);
    });

    if (capBreach) {
      alertTier = "CAP_BREACH";
      alertCls = "chip-red";
    }
    const chip = document.getElementById("runway-alert-chip");
    chip.className = `chip ${alertCls}`;
    chip.textContent = `Alert: ${alertTier}`;

    const depChip = document.getElementById("mc-deplete-chip");
    depChip.textContent = `Depletion Prob: ${mc.depletionProbabilityPct}%`;
    depChip.className =
      mc.depletionProbabilityPct >= 80
        ? "chip chip-red"
        : mc.depletionProbabilityPct >= 30
        ? "chip chip-amber"
        : "chip chip-emerald";

    const fmtMo = (m) => (m > 24 ? "24+" : String(m));
    const mcRunwayStr =
      mc.p10RunwayMonths > 24 && mc.p50RunwayMonths > 24 && mc.p90RunwayMonths > 24
        ? "All 24+ mo"
        : `${fmtMo(mc.p10RunwayMonths)}/${fmtMo(mc.p50RunwayMonths)}/${fmtMo(mc.p90RunwayMonths)} mo`;
    document.getElementById("mc-dd-label").textContent = `avg max DD: ${(mc.avgMaxDrawdownBps / 100).toFixed(1)}%`;
    document.getElementById("hero-liquid").textContent = fmtUsd(totalLiquid);
    document.getElementById("hero-runway").textContent = runwayText;
    document.getElementById("kpi-burn").textContent = `${fmtCompact(grossBurn)} / ${netBurn <= 0 ? fmtCompact(-netBurn).replace("$", "+$") : fmtCompact(netBurn)}`;
    document.getElementById("kpi-mc-runway").textContent = mcRunwayStr;
    document.getElementById("kpi-deplete").textContent = depleteMonth ? `Month ${depleteMonth}` : "Beyond 24 mo";

    // Draw SVG Monte Carlo fan chart (p10-p90 shaded envelope + p50 median + base overlay)
    const svg = document.getElementById("runway-svg");
    const maxY = Math.max(...p90Series, ...points.map((p) => p.rem), 100000);
    const padL = 58, padR = 16, padT = 18, padB = 28;
    const W = 560, H = 190;
    const sx = (m) => padL + (m / 24) * (W - padL - padR);
    const sy = (v) => H - padB - (v / maxY) * (H - padT - padB);

    const toPoly = (arr) => arr.map((v, m) => `${sx(m).toFixed(1)},${sy(v).toFixed(1)}`).join(" ");
    const bandPts = [
      ...p90Series.map((v, m) => `${sx(m).toFixed(1)},${sy(v).toFixed(1)}`),
      ...p10Series
        .slice()
        .reverse()
        .map((v, i) => `${sx(24 - i).toFixed(1)},${sy(v).toFixed(1)}`),
    ].join(" ");
    const basePts = points.map((p) => `${sx(p.m).toFixed(1)},${sy(p.rem).toFixed(1)}`).join(" ");
    const medAreaPts = `${sx(0).toFixed(1)},${sy(0).toFixed(1)} ${toPoly(p50Series)} ${sx(24).toFixed(1)},${sy(0).toFixed(1)}`;

    let grid = "";
    [0, 0.25, 0.5, 0.75, 1].forEach((f) => {
      const y = sy(maxY * f);
      grid += `<line x1="${padL}" y1="${y}" x2="${W - padR}" y2="${y}" stroke="rgba(148,163,184,0.14)" stroke-dasharray="3,4"/>`;
      grid += `<text x="${padL - 6}" y="${y + 4}" text-anchor="end" fill="#8fa2bf" font-size="10" font-family="ui-monospace,monospace">${Math.round((maxY * f) / 1000)}k</text>`;
    });
    [0, 6, 12, 18, 24].forEach((m) => {
      grid += `<text x="${sx(m)}" y="${H - 9}" text-anchor="middle" fill="#8fa2bf" font-size="10" font-family="ui-monospace,monospace">M${m}</text>`;
    });

    svg.innerHTML = `
      <defs>
        <linearGradient id="mcBandGrad" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="#38bdf8" stop-opacity="0.28"/>
          <stop offset="100%" stop-color="#f5b700" stop-opacity="0.12"/>
        </linearGradient>
        <linearGradient id="runwayGrad" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="#10b981" stop-opacity="0.26"/>
          <stop offset="100%" stop-color="#10b981" stop-opacity="0.02"/>
        </linearGradient>
      </defs>
      ${grid}
      <polygon points="${bandPts}" fill="url(#mcBandGrad)" />
      <polygon points="${medAreaPts}" fill="url(#runwayGrad)" />
      <polyline points="${basePts}" fill="none" stroke="#94a3b8" stroke-width="1.4" stroke-dasharray="2,3" />
      <polyline points="${toPoly(p90Series)}" fill="none" stroke="#38bdf8" stroke-width="1.8" stroke-dasharray="5,3" />
      <polyline points="${toPoly(p10Series)}" fill="none" stroke="#f5b700" stroke-width="1.8" stroke-dasharray="5,3" />
      <polyline points="${toPoly(p50Series)}" fill="none" stroke="#34d399" stroke-width="2.6" stroke-linejoin="round" />
      <circle cx="${sx(0)}" cy="${sy(totalLiquid)}" r="4" fill="#38bdf8" />
    `;
  }

  function applyPreset(key) {
    const p = PRESETS[key];
    activePreset = { ...p };
    elPayroll.value = p.payroll;
    elGrants.value = p.grants;
    elOps.value = p.ops;
    elReserve.value = p.reserve;
    elInflow.value = p.inflow;
    elEpochDay.value = p.epochDay;
    document.querySelectorAll("#panel-treasury .preset-group .btn").forEach((b) => b.classList.remove("active"));
    document.getElementById(`preset-${key}`).classList.add("active");
    renderTreasury();
  }
  document.getElementById("preset-balanced").addEventListener("click", () => applyPreset("balanced"));
  document.getElementById("preset-burn").addEventListener("click", () => applyPreset("burn"));
  document.getElementById("preset-sustain").addEventListener("click", () => applyPreset("sustain"));
  document.getElementById("preset-breach").addEventListener("click", () => applyPreset("breach"));
  [elPayroll, elGrants, elOps, elReserve, elInflow, elEpochDay, elMcBurnVol, elMcInflowVol, elMcFreezeProb].forEach((el) => el.addEventListener("input", renderTreasury));

  // --- TAB 2: Milestone & Streaming Escrow ---
  const ESCROW_TEMPLATES = {
    arb: {
      chainId: 421614,
      label: "Arbitrum Buildathon Grant",
      linear: 100000,
      cliffDays: 10,
      durationDays: 100,
      milestones: [
        { title: "M1 · Testnet Contract Deploy", amount: 20000, approved: true },
        { title: "M2 · Fuzz & Invariant Audit", amount: 30000, approved: false },
      ],
    },
    rh: {
      chainId: 46630,
      label: "Robinhood Builder Payroll",
      linear: 60000,
      cliffDays: 14,
      durationDays: 90,
      milestones: [
        { title: "M1 · Adapter & RPC Verifier", amount: 15000, approved: true },
        { title: "M2 · Production Launch Review", amount: 25000, approved: false },
      ],
    },
  };
  let escrowState = cloneEscrow("arb");

  function cloneEscrow(key) {
    const t = ESCROW_TEMPLATES[key];
    return {
      key,
      chainId: t.chainId,
      linear: t.linear,
      cliffDays: t.cliffDays,
      durationDays: t.durationDays,
      milestones: t.milestones.map((m) => ({ ...m })),
      day: 50,
      disputed: false,
      cancelled: false,
      clawedBack: 0,
      owedAtCancel: 0,
    };
  }

  function linearVestedAt(state, day) {
    if (day < state.cliffDays || day <= 0) return 0;
    if (day >= state.durationDays) return state.linear;
    return Math.floor((state.linear * day) / state.durationDays);
  }

  function renderEscrow() {
    const slider = document.getElementById("esc-day-slider");
    slider.max = escrowState.durationDays + 10;
    slider.value = escrowState.day;
    const msTotal = escrowState.milestones.reduce((a, m) => a + m.amount, 0);
    const msApproved = escrowState.milestones.reduce((a, m) => a + (m.approved ? m.amount : 0), 0);
    const total = escrowState.linear + msTotal;

    const linVested = escrowState.cancelled
      ? Math.max(0, escrowState.owedAtCancel - msApproved)
      : linearVestedAt(escrowState, escrowState.day);
    const claimable = escrowState.disputed ? 0 : escrowState.cancelled ? escrowState.owedAtCancel : linVested + msApproved;
    const clawback = escrowState.cancelled ? escrowState.clawedBack : total - (linVested + msApproved);

    document.getElementById("esc-day-label").textContent = `Day ${escrowState.day} of ${escrowState.durationDays}`;
    document.getElementById("esc-cliff-label").textContent = escrowState.cliffDays;
    document.getElementById("esc-total").textContent = fmtUsd(total);
    document.getElementById("esc-linear").textContent = fmtUsd(linVested);
    document.getElementById("esc-claimable").textContent = fmtUsd(claimable);
    document.getElementById("esc-clawback").textContent = fmtUsd(clawback);

    const statusChip = document.getElementById("esc-status-chip");
    if (escrowState.cancelled) {
      statusChip.className = "chip chip-red";
      statusChip.textContent = "Cancelled · Pro-Rata Locked";
    } else if (escrowState.disputed) {
      statusChip.className = "chip chip-amber";
      statusChip.textContent = "Dispute Frozen by Arbiter";
    } else {
      statusChip.className = "chip chip-cyan";
      statusChip.textContent = "Active Stream";
    }

    const msList = document.getElementById("milestone-list");
    msList.innerHTML = "";
    escrowState.milestones.forEach((m, i) => {
      const div = document.createElement("div");
      div.className = "milestone-item";
      div.innerHTML = `
        <div>
          <strong>${m.title}</strong>
          <div class="c-muted">${fmtUsd(m.amount)} USDG · ${m.approved ? '<span class="c-green">Approved</span>' : '<span class="c-amber">Pending arbiter</span>'}</div>
        </div>
        <button class="btn btn-sm ${m.approved ? "btn-ghost" : "btn-emerald"}" ${escrowState.cancelled || escrowState.disputed ? "disabled" : ""}>
          ${m.approved ? "Approved" : "Approve Milestone"}
        </button>
      `;
      div.querySelector("button").addEventListener("click", () => {
        if (!escrowState.cancelled && !escrowState.disputed) {
          m.approved = !m.approved;
          renderEscrow();
        }
      });
      msList.appendChild(div);
    });

    const startUnix = 1802055660; // 2027-02-08T03:01Z HackQuest open
    const payload = {
      schemaVersion: "pulsevault.escrow.v1",
      chainId: escrowState.chainId,
      token: "USDG",
      decimals: 6,
      startTime: startUnix,
      cliffTime: startUnix + escrowState.cliffDays * 86400,
      endTime: startUnix + escrowState.durationDays * 86400,
      linearAmount: String(escrowState.linear * UNIT),
      milestoneAmounts: escrowState.milestones.map((m) => String(m.amount * UNIT)),
      totalDeposit: String(total * UNIT),
      solvencyCheck: true,
    };
    document.getElementById("escrow-json").textContent = JSON.stringify(payload, null, 2);

    // Draw vesting SVG
    const svg = document.getElementById("escrow-svg");
    const W = 560, H = 190, padL = 56, padR = 16, padT = 18, padB = 28;
    const maxDay = escrowState.durationDays + 10;
    const sx = (d) => padL + (d / maxDay) * (W - padL - padR);
    const sy = (v) => H - padB - (v / total) * (H - padT - padB);

    let pts = [];
    for (let d = 0; d <= maxDay; d += 2) {
      const yVal = linearVestedAt(escrowState, d) + msApproved;
      pts.push(`${sx(d).toFixed(1)},${sy(Math.min(yVal, total)).toFixed(1)}`);
    }
    const curX = sx(escrowState.day);
    const curY = sy(Math.min(linVested + msApproved, total));
    const cliffX = sx(escrowState.cliffDays);

    let grid = "";
    [0, 0.5, 1].forEach((f) => {
      const y = sy(total * f);
      grid += `<line x1="${padL}" y1="${y}" x2="${W - padR}" y2="${y}" stroke="rgba(148,163,184,0.14)" stroke-dasharray="3,4"/>`;
      grid += `<text x="${padL - 6}" y="${y + 4}" text-anchor="end" fill="#8fa2bf" font-size="10" font-family="ui-monospace,monospace">${Math.round((total * f) / 1000)}k</text>`;
    });
    [0, escrowState.cliffDays, Math.round(escrowState.durationDays / 2), escrowState.durationDays].forEach((d) => {
      grid += `<text x="${sx(d)}" y="${H - 9}" text-anchor="middle" fill="#8fa2bf" font-size="10" font-family="ui-monospace,monospace">D${d}</text>`;
    });

    svg.innerHTML = `
      ${grid}
      <line x1="${cliffX}" y1="${padT}" x2="${cliffX}" y2="${H - padB}" stroke="#f5b700" stroke-width="1.4" stroke-dasharray="4,3"/>
      <text x="${cliffX + 4}" y="${padT + 11}" fill="#f5b700" font-size="10" font-family="ui-monospace,monospace">CLIFF</text>
      <polyline points="${pts.join(" ")}" fill="none" stroke="#38bdf8" stroke-width="2.6"/>
      <line x1="${curX}" y1="${padT}" x2="${curX}" y2="${H - padB}" stroke="rgba(52,211,153,0.4)" stroke-width="1.5"/>
      <circle cx="${curX}" cy="${curY}" r="5" fill="#34d399" stroke="#070b14" stroke-width="1.5"/>
    `;
  }

  document.getElementById("esc-day-slider").addEventListener("input", (e) => {
    escrowState.day = Number(e.target.value);
    renderEscrow();
  });
  document.getElementById("esc-preset-arb").addEventListener("click", () => {
    escrowState = cloneEscrow("arb");
    document.getElementById("esc-preset-arb").classList.add("active");
    document.getElementById("esc-preset-rh").classList.remove("active");
    renderEscrow();
  });
  document.getElementById("esc-preset-rh").addEventListener("click", () => {
    escrowState = cloneEscrow("rh");
    document.getElementById("esc-preset-rh").classList.add("active");
    document.getElementById("esc-preset-arb").classList.remove("active");
    renderEscrow();
  });
  document.getElementById("btn-dispute").addEventListener("click", () => {
    if (escrowState.cancelled) return;
    escrowState.disputed = !escrowState.disputed;
    document.getElementById("escrow-action-banner").innerHTML = escrowState.disputed
      ? `<strong class="c-amber">Dispute Frozen:</strong> <code>freezeDispute()</code> locked withdrawals until arbiter calls zero-sum <code>resolveDispute(recipient, clawback)</code>.`
      : `Invariant check: <code>escrow.balanceOf &gt;= totalReserved + totalQuarantined</code> holds across every transition.`;
    renderEscrow();
  });
  document.getElementById("btn-cancel-stream").addEventListener("click", () => {
    if (escrowState.cancelled || escrowState.disputed) return;
    const msTotal = escrowState.milestones.reduce((a, m) => a + m.amount, 0);
    const msApproved = escrowState.milestones.reduce((a, m) => a + (m.approved ? m.amount : 0), 0);
    const owed = linearVestedAt(escrowState, escrowState.day) + msApproved;
    const total = escrowState.linear + msTotal;
    escrowState.cancelled = true;
    escrowState.owedAtCancel = owed;
    escrowState.clawedBack = total - owed;
    document.getElementById("escrow-action-banner").innerHTML = `<strong class="c-red">Stream Cancelled at Day ${escrowState.day}:</strong> <code>${fmtUsd(owed)}</code> remains owed to recipient; <code>${fmtUsd(escrowState.clawedBack)}</code> clawed back to funder. Zero micro-USDG created or lost.`;
    renderEscrow();
  });
  document.getElementById("btn-reset-escrow").addEventListener("click", () => {
    escrowState = cloneEscrow(escrowState.key);
    document.getElementById("escrow-action-banner").innerHTML = `Invariant check: <code>escrow.balanceOf &gt;= totalReserved + totalQuarantined</code> holds across every transition.`;
    renderEscrow();
  });

  // --- TAB 3: Paxos Compliance & Freeze Lab ---
  let lab = {
    bobFrozen: true,
    bobWiped: false,
    batchRan: false,
    accounts: [
      { name: "Alice", addr: "0x1111…a11c", payout: 20000, naive: 0, pvPaid: 0, pvQuar: 0 },
      { name: "Bob", addr: "0x2002…b0b0", payout: 30000, naive: 0, pvPaid: 0, pvQuar: 0 },
      { name: "Carol", addr: "0x2003…ca01", payout: 25000, naive: 0, pvPaid: 0, pvQuar: 0 },
      { name: "Dave", addr: "0x2004…da7e", payout: 15000, naive: 0, pvPaid: 0, pvQuar: 0 },
    ],
    logs: ["[READY] Paxos Compliance Lab initialized. Bob is currently FROZEN by AssetProtectionRole."],
  };

  function runComplianceBatch() {
    lab.batchRan = true;
    const anyFrozen = lab.bobFrozen;
    lab.accounts.forEach((a) => {
      if (anyFrozen) {
        a.naive = 0;
      } else {
        a.naive += a.payout;
      }
      if (a.name === "Bob" && lab.bobFrozen) {
        a.pvQuar += a.payout;
      } else {
        a.pvPaid += a.payout;
      }
    });
    if (anyFrozen) {
      lab.logs.unshift(
        `[NAIVE REVERT] transfer(Bob, 30,000 USDG) reverted FrozenAddress(0x2002) -> Alice, Carol, Dave got $0!`,
        `[PULSEVAULT OK] Disbursed $60,000 to Alice/Carol/Dave; quarantined $30,000 for Bob. LP peg = 1.000000 USDG.`
      );
    } else {
      lab.logs.unshift(`[OK] All 4 accounts settled ($90,000 total) on both vaults.`);
    }
    renderLab();
  }

  function renderLab() {
    const totalQ = lab.accounts.reduce((s, a) => s + a.pvQuar, 0);
    document.getElementById("btn-freeze-bob").disabled = lab.bobFrozen;
    document.getElementById("btn-unfreeze-bob").disabled = !lab.bobFrozen;
    document.getElementById("lab-quarantine-chip").textContent = `totalQuarantined: ${fmtUsd(totalQ)}`;

    const renderSide = (id, key, showQuar) => {
      const box = document.getElementById(id);
      box.innerHTML = lab.accounts
        .map((a) => {
          const isBob = a.name === "Bob";
          const status = isBob && lab.bobFrozen
            ? '<span class="c-red">FROZEN</span>'
            : isBob && lab.bobWiped
            ? '<span class="c-amber">WIPED</span>'
            : '<span class="c-green">HEALTHY</span>';
          const val = showQuar
            ? `${fmtUsd(a.pvPaid)}${a.pvQuar > 0 ? ` <span class="c-amber">(+${fmtUsd(a.pvQuar)} Q)</span>` : ""}`
            : `${fmtUsd(a.naive)}${lab.batchRan && lab.bobFrozen ? ' <span class="c-red">(REVERT)</span>' : ""}`;
          return `<div class="milestone-item" style="margin-bottom:6px"><span><strong>${a.name}</strong> <code class="mono">${a.addr}</code> · ${status}</span><span class="mono">${val}</span></div>`;
        })
        .join("");
    };
    renderSide("naive-ledger", "naive", false);
    renderSide("pv-ledger", "pvPaid", true);

    document.getElementById("naive-status").textContent =
      lab.batchRan && lab.bobFrozen ? "REVERTED ($0 Paid)" : lab.bobFrozen ? "Blocked on Freeze" : "Ready";
    document.getElementById("pv-status").textContent =
      totalQ > 0 ? "Isolated · Solvent" : "Zero Contagion";
    document.getElementById("lab-log").textContent = lab.logs.slice(0, 6).join("\n");
  }

  document.getElementById("btn-freeze-bob").addEventListener("click", () => {
    lab.bobFrozen = true;
    lab.logs.unshift("[PAXOS] freeze(0x2002) emitted — Bob blocked from USDG transfers.");
    renderLab();
  });
  document.getElementById("btn-unfreeze-bob").addEventListener("click", () => {
    lab.bobFrozen = false;
    lab.logs.unshift("[PAXOS] unfreeze(0x2002) emitted — Bob may now claim quarantined USDG.");
    renderLab();
  });
  document.getElementById("btn-wipe-bob").addEventListener("click", () => {
    if (!lab.bobFrozen) {
      lab.logs.unshift("[GUARD] wipeFrozenAddress(Bob) reverted NotFrozen — address must be frozen first.");
    } else {
      lab.bobWiped = true;
      lab.logs.unshift("[PAXOS] wipeFrozenAddress(0x2002) simulated — Bob's wallet balance zeroed; vault accounting remains solvent.");
    }
    renderLab();
  });
  document.getElementById("btn-run-batch").addEventListener("click", runComplianceBatch);
  document.getElementById("btn-claim-quarantine").addEventListener("click", () => {
    const bob = lab.accounts.find((a) => a.name === "Bob");
    if (bob.pvQuar === 0) {
      lab.logs.unshift("[GUARD] claimQuarantined(Bob) reverted NothingToClaim.");
    } else if (lab.bobFrozen) {
      lab.logs.unshift("[GUARD] claimQuarantined(Bob) reverted AccountStillFrozen — funds stay safely locked in vault.");
    } else {
      bob.pvPaid += bob.pvQuar;
      lab.logs.unshift(`[CLAIM OK] Bob claimed ${fmtUsd(bob.pvQuar)} from quarantine after unfreeze.`);
      bob.pvQuar = 0;
    }
    renderLab();
  });
  document.getElementById("btn-reset-lab").addEventListener("click", () => {
    lab.bobFrozen = true;
    lab.bobWiped = false;
    lab.batchRan = false;
    lab.accounts.forEach((a) => { a.naive = 0; a.pvPaid = 0; a.pvQuar = 0; });
    lab.logs = ["[READY] Paxos Compliance Lab reset. Bob is FROZEN."];
    renderLab();
  });

  // --- TAB 4: Live Arbitrum & Robinhood Chain Telemetry ---
  function renderTelemetry(data) {
    document.getElementById("telemetry-verified-at").textContent =
      `Verified: ${data.verifiedAt.replace("T", " ").slice(0, 19)} UTC`;
    const tbody = document.getElementById("chain-tbody");
    tbody.innerHTML = data.networks
      .map((n) => {
        const cls = n.status === "LIVE" ? "c-green" : "c-amber";
        const usdgCell = n.usdg
          ? `<code title="${n.usdg.address}">${shortAddr(n.usdg.address)}</code>`
          : `<span class="c-muted">MockUSDG fallback</span>`;
        const supCell = n.usdg
          ? `${n.usdg.symbol} (${n.usdg.decimals} dec) · <strong>${n.usdg.totalSupplyFormatted}</strong>`
          : `<span class="c-muted">No canonical testnet USDG</span>`;
        return `
          <tr>
            <td><strong>${n.name}</strong>${n.isTestnet ? ' <span class="c-muted">(testnet)</span>' : ""}</td>
            <td class="${cls}">${n.status}</td>
            <td class="mono">${n.chainId ?? "—"}</td>
            <td class="mono">${n.blockNumber ? n.blockNumber.toLocaleString("en-US") : "—"}</td>
            <td>${usdgCell}</td>
            <td>${supCell}</td>
            <td class="mono">${n.latencyMs ? `${n.latencyMs}ms` : "—"}</td>
          </tr>`;
      })
      .join("");
  }

  document.getElementById("btn-live-rpc").addEventListener("click", async () => {
    const btn = document.getElementById("btn-live-rpc");
    btn.disabled = true;
    btn.textContent = "Querying RPCs…";
    const updated = JSON.parse(JSON.stringify(EMBEDDED_TELEMETRY));
    await Promise.all(
      updated.networks.map(async (net) => {
        const t0 = performance.now();
        try {
          const [cidRes, blkRes] = await Promise.all([
            fetch(net.rpcUrl, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_chainId", params: [] }) }),
            fetch(net.rpcUrl, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_blockNumber", params: [] }) }),
          ]);
          const cid = parseInt((await cidRes.json()).result, 16);
          const blk = parseInt((await blkRes.json()).result, 16);
          net.chainId = cid;
          net.blockNumber = blk;
          net.latencyMs = Math.round(performance.now() - t0);
          net.status = "LIVE";
        } catch {
          net.status = "CORS/OFFLINE";
        }
      })
    );
    updated.verifiedAt = new Date().toISOString();
    renderTelemetry(updated);
    btn.disabled = false;
    btn.textContent = "Re-Verify Public RPCs Live";
  });

  // --- Optional Read-Only EIP-1193 Wallet Connect (ZERO transactions or signatures) ---
  const walletBtn = document.getElementById("btn-wallet-connect");
  const walletBar = document.getElementById("wallet-bar");
  const walletInfo = document.getElementById("wallet-bar-info");
  const walletDismiss = document.getElementById("btn-wallet-dismiss");
  let walletAccount = null;
  let walletListenersBound = false;

  const encodeAddrArg = (addr) => addr.toLowerCase().replace(/^0x/, "").padStart(64, "0");

  async function refreshWalletReadOnly() {
    const eth = window.ethereum;
    if (!eth || !walletAccount) return;
    try {
      const chainHex = await eth.request({ method: "eth_chainId" });
      const chainId = parseInt(chainHex, 16);
      const profile = CHAIN_PROFILES.find((p) => p.chainId === chainId);
      const balHex = await eth.request({ method: "eth_getBalance", params: [walletAccount, "latest"] });
      const ethBal = (Number(BigInt(balHex || "0x0")) / 1e18).toFixed(4);

      let usdgPart = `<span class="c-muted">USDG: unsupported chain (use MockUSDG on 46630)</span>`;
      if (profile && profile.usdgAddress) {
        const padded = encodeAddrArg(walletAccount);
        const [uBalHex, frozenHex] = await Promise.all([
          eth.request({ method: "eth_call", params: [{ to: profile.usdgAddress, data: `0x70a08231${padded}` }, "latest"] }).catch(() => null),
          eth.request({ method: "eth_call", params: [{ to: profile.usdgAddress, data: `0xe5839836${padded}` }, "latest"] }).catch(() => null),
        ]);
        const usdgBal = uBalHex && uBalHex !== "0x" ? (Number(BigInt(uBalHex)) / UNIT).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 }) : "—";
        const isFrozen = frozenHex && frozenHex !== "0x" ? BigInt(frozenHex) !== 0n : null;
        const freezeTag =
          isFrozen === null
            ? `<span class="c-muted">isFrozen: n/a</span>`
            : isFrozen
            ? `<span class="c-red">FROZEN</span>`
            : `<span class="c-green">Clear</span>`;
        usdgPart = `<span>USDG: <strong>${usdgBal}</strong> · Paxos: ${freezeTag}</span>`;
      }

      const chainLabel = profile ? `${profile.name} (${chainId})` : `Chain ${chainId}`;
      walletBtn.textContent = `${shortAddr(walletAccount)} · Disconnect`;
      walletBtn.classList.add("connected");
      walletInfo.innerHTML = `<span class="chip chip-emerald">Read-Only Connected</span><code>${shortAddr(walletAccount)}</code><span>${chainLabel}</span><span>ETH: <strong>${ethBal}</strong></span>${usdgPart}`;
      walletBar.classList.add("visible");
    } catch {
      walletInfo.innerHTML = `<span class="chip chip-amber">Read-Only Fallback</span><span>Could not query wallet RPC — simulation remains active.</span>`;
      walletBar.classList.add("visible");
    }
  }

  function disconnectWallet() {
    walletAccount = null;
    walletBtn.textContent = "Connect Wallet";
    walletBtn.classList.remove("connected");
    walletBar.classList.remove("visible");
  }

  walletBtn.addEventListener("click", async () => {
    if (walletAccount) {
      disconnectWallet();
      return;
    }
    const eth = window.ethereum;
    if (!eth || typeof eth.request !== "function") {
      walletInfo.innerHTML = `<span class="chip chip-muted">Offline / No Wallet</span><span>No EIP-1193 wallet detected (e.g., MetaMask / Rabby). Read-only simulation remains active — zero transactions required.</span>`;
      walletBar.classList.add("visible");
      return;
    }
    try {
      const accounts = await eth.request({ method: "eth_requestAccounts" });
      const first = Array.isArray(accounts) && typeof accounts[0] === "string" ? accounts[0] : "";
      if (!/^0x[0-9a-fA-F]{40}$/.test(first)) {
        walletInfo.innerHTML = `<span class="chip chip-muted">No Account</span><span>No valid EVM account shared. Staying in read-only simulation mode.</span>`;
        walletBar.classList.add("visible");
        return;
      }
      walletAccount = first;
      if (!walletListenersBound && typeof eth.on === "function") {
        walletListenersBound = true;
        eth.on("accountsChanged", (accs) => {
          const next = Array.isArray(accs) && typeof accs[0] === "string" ? accs[0] : "";
          if (!/^0x[0-9a-fA-F]{40}$/.test(next)) disconnectWallet();
          else {
            walletAccount = next;
            refreshWalletReadOnly();
          }
        });
        eth.on("chainChanged", () => {
          if (walletAccount) refreshWalletReadOnly();
        });
      }
      await refreshWalletReadOnly();
    } catch {
      walletInfo.innerHTML = `<span class="chip chip-amber">Cancelled</span><span>Wallet connection rejected or unavailable. Staying in read-only simulation mode.</span>`;
      walletBar.classList.add("visible");
    }
  });
  walletDismiss.addEventListener("click", () => walletBar.classList.remove("visible"));

  // --- Initial Render ---
  renderTreasury();
  renderEscrow();
  runComplianceBatch();
  renderTelemetry(EMBEDDED_TELEMETRY);
