#!/usr/bin/env node
/**
 * PulseVault USDG — Live Read-Only RPC Verifier for Arbitrum & Robinhood Chain.
 * Sends ZERO transactions and spends $0.00.
 *
 * Saves verified telemetry JSON to:
 *   - deployments/chain-telemetry.json
 *   - docs/chain-telemetry.json
 */
import { writeFileSync } from "node:fs";
import { resolve } from "node:path";

const NETWORKS = [
  {
    key: "arbitrumSepolia",
    name: "Arbitrum Sepolia",
    expectedChainId: 421614,
    isTestnet: true,
    rpcs: [
      process.env.ARBITRUM_SEPOLIA_RPC_URL || "https://sepolia-rollup.arbitrum.io/rpc",
      "https://arbitrum-sepolia-rpc.publicnode.com",
    ],
    explorerUrl: "https://sepolia.arbiscan.io",
    usdgAddress: "0xFFC95faa3d63Cde504a05B567C600B78C0b41892",
    oftBridgeAddress: null,
    docsUrl: "https://docs.paxos.com/guides/stablecoin/usdg",
  },
  {
    key: "robinhoodTestnet",
    name: "Robinhood Chain Testnet",
    expectedChainId: 46630,
    isTestnet: true,
    rpcs: [
      process.env.ROBINHOOD_TESTNET_RPC_URL || "https://rpc.testnet.chain.robinhood.com",
      "https://rpc.testnet.chain.robinhood.com/rpc",
    ],
    explorerUrl: "https://explorer.testnet.chain.robinhood.com",
    usdgAddress: null,
    oftBridgeAddress: null,
    docsUrl: "https://docs.robinhood.com/chain/",
  },
  {
    key: "arbitrumOne",
    name: "Arbitrum One",
    expectedChainId: 42161,
    isTestnet: false,
    rpcs: [
      "https://arb1.arbitrum.io/rpc",
      "https://arbitrum-one-rpc.publicnode.com",
    ],
    explorerUrl: "https://arbiscan.io",
    usdgAddress: "0x004B506865409877C9fA29bfb1ebA929984B9bbC",
    oftBridgeAddress: "0xC3274Ec3f772D8534575EaAd5231cf250a48b6b6",
    docsUrl: "https://docs.paxos.com/guides/stablecoin/usdg",
  },
  {
    key: "robinhoodMainnet",
    name: "Robinhood Chain Mainnet",
    expectedChainId: 4663,
    isTestnet: false,
    rpcs: [
      "https://rpc.mainnet.chain.robinhood.com",
    ],
    explorerUrl: "https://robinhoodchain.blockscout.com",
    usdgAddress: "0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168",
    oftBridgeAddress: null,
    docsUrl: "https://docs.robinhood.com/chain/",
  },
];

async function rpcCall(url, method, params, timeoutMs = 9000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
      signal: controller.signal,
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const body = await res.json();
    if (body.error) throw new Error(body.error.message || JSON.stringify(body.error));
    return body.result;
  } finally {
    clearTimeout(timer);
  }
}

function decodeAbiString(hex) {
  if (!hex || hex === "0x" || hex.length < 130) return null;
  try {
    const len = parseInt(hex.slice(66, 130), 16);
    if (!Number.isFinite(len) || len <= 0 || len > 128) return null;
    return Buffer.from(hex.slice(130, 130 + len * 2), "hex").toString("utf8");
  } catch {
    return null;
  }
}

function formatUnits6(raw) {
  const v = BigInt(raw);
  const whole = (v / 1_000_000n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  const frac = (v % 1_000_000n).toString().padStart(6, "0").slice(0, 2);
  return `${whole}.${frac}`;
}

async function verifyNetwork(net) {
  let lastErr = "no RPC responded";
  for (const rpcUrl of net.rpcs) {
    try {
      const start = Date.now();
      const [chainIdHex, blockHex, gasPriceHex] = await Promise.all([
        rpcCall(rpcUrl, "eth_chainId", []),
        rpcCall(rpcUrl, "eth_blockNumber", []),
        rpcCall(rpcUrl, "eth_gasPrice", []),
      ]);
      const latencyMs = Date.now() - start;
      const chainId = parseInt(chainIdHex, 16);
      const blockNumber = parseInt(blockHex, 16);
      const gasPriceGwei = Number(BigInt(gasPriceHex || "0x0")) / 1e9;

      const entry = {
        key: net.key,
        name: net.name,
        status: chainId === net.expectedChainId ? "LIVE" : "CHAIN_MISMATCH",
        isTestnet: net.isTestnet,
        rpcUrl,
        explorerUrl: net.explorerUrl,
        docsUrl: net.docsUrl,
        chainId,
        expectedChainId: net.expectedChainId,
        blockNumber,
        gasPriceGwei: Number(gasPriceGwei.toFixed(6)),
        latencyMs,
        usdg: null,
        oftBridgeBytes: null,
      };

      if (net.usdgAddress) {
        const [code, nameHex, symHex, decHex, supplyHex] = await Promise.all([
          rpcCall(rpcUrl, "eth_getCode", [net.usdgAddress, "latest"]),
          rpcCall(rpcUrl, "eth_call", [{ to: net.usdgAddress, data: "0x06fdde03" }, "latest"]).catch(() => null),
          rpcCall(rpcUrl, "eth_call", [{ to: net.usdgAddress, data: "0x95d89b41" }, "latest"]).catch(() => null),
          rpcCall(rpcUrl, "eth_call", [{ to: net.usdgAddress, data: "0x313ce567" }, "latest"]).catch(() => null),
          rpcCall(rpcUrl, "eth_call", [{ to: net.usdgAddress, data: "0x18160ddd" }, "latest"]).catch(() => null),
        ]);
        const codeBytes = code && code.length > 2 ? (code.length - 2) / 2 : 0;
        const rawSupply = supplyHex && supplyHex !== "0x" ? BigInt(supplyHex).toString() : "0";
        entry.usdg = {
          address: net.usdgAddress,
          codeBytes,
          live: codeBytes > 0,
          name: decodeAbiString(nameHex),
          symbol: decodeAbiString(symHex),
          decimals: decHex && decHex !== "0x" ? parseInt(decHex, 16) : null,
          totalSupplyRaw: rawSupply,
          totalSupplyFormatted: formatUnits6(rawSupply),
        };
      }

      if (net.oftBridgeAddress) {
        const oftCode = await rpcCall(rpcUrl, "eth_getCode", [net.oftBridgeAddress, "latest"]).catch(() => "0x");
        entry.oftBridgeAddress = net.oftBridgeAddress;
        entry.oftBridgeBytes = oftCode && oftCode.length > 2 ? (oftCode.length - 2) / 2 : 0;
      }

      return entry;
    } catch (err) {
      lastErr = `${rpcUrl}: ${err.message}`;
    }
  }
  return {
    key: net.key,
    name: net.name,
    status: "UNREACHABLE",
    isTestnet: net.isTestnet,
    rpcUrl: net.rpcs[0],
    explorerUrl: net.explorerUrl,
    docsUrl: net.docsUrl,
    chainId: null,
    expectedChainId: net.expectedChainId,
    blockNumber: null,
    error: lastErr,
    usdg: net.usdgAddress ? { address: net.usdgAddress, live: false } : null,
  };
}

async function main() {
  console.log("PulseVault USDG — Read-only live RPC verification ($0.00 spend)");
  console.log("===============================================================");
  const results = await Promise.all(NETWORKS.map(verifyNetwork));
  const payload = {
    verifiedAt: new Date().toISOString(),
    mode: "read-only",
    spendUsd: 0,
    networks: results,
  };

  for (const r of results) {
    const usdgNote = r.usdg
      ? r.usdg.live
        ? `USDG LIVE (${r.usdg.symbol || "?"} ${r.usdg.decimals ?? "?"} dec, supply ${r.usdg.totalSupplyFormatted}, ${r.usdg.codeBytes}B proxy)`
        : `USDG ${r.usdg.address} UNVERIFIED`
      : "No canonical testnet USDG published — MockUSDG fallback configured";
    console.log(
      `[${r.status}] ${r.name.padEnd(24)} chainId=${r.chainId ?? "?"} block=${r.blockNumber ?? "?"} (${r.latencyMs ?? "-"}ms) | ${usdgNote}`
    );
  }

  const outPaths = [
    resolve(process.cwd(), "deployments/chain-telemetry.json"),
    resolve(process.cwd(), "docs/chain-telemetry.json"),
  ];
  for (const p of outPaths) {
    writeFileSync(p, `${JSON.stringify(payload, null, 2)}\n`);
  }
  console.log(`\nSaved verified telemetry to deployments/chain-telemetry.json and docs/chain-telemetry.json`);

  const arbOk = results.find((r) => r.key === "arbitrumSepolia")?.status === "LIVE";
  const rhOk = results.find((r) => r.key === "robinhoodTestnet")?.status === "LIVE";
  if (!arbOk || !rhOk) {
    console.error("Warning: One or both primary target testnets did not report LIVE.");
    process.exitCode = 1;
  }
}

main().catch((err) => {
  console.error("Fatal:", err);
  process.exit(1);
});
