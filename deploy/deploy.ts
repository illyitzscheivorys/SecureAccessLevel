import { DeployFunction } from "hardhat-deploy/types";
import { HardhatRuntimeEnvironment } from "hardhat/types";

/**
 * Deploys PrivateAccessLevel (multi-tier 0/1/2) with thresholds T1 and T2.
 *
 * Priority of threshold sources:
 *  1) hre.network.config.accessThresholds: { t1: number|string|bigint, t2: number|string|bigint }
 *  2) ENV ACCESS_T1, ACCESS_T2 (decimal strings) or ACCESS_THRESHOLDS="t1,t2"
 *  3) Fallback: T1=10, T2=20 (with a warning)
 *
 * Examples:
 *  ACCESS_T1=5 ACCESS_T2=15 yarn hardhat deploy --network sepolia --tags PrivateAccessLevel
 *  ACCESS_THRESHOLDS="8,21" yarn hardhat deploy --network sepolia --tags PrivateAccessLevel
 */
const func: DeployFunction = async function (hre: HardhatRuntimeEnvironment) {
  const { deployments, getNamedAccounts, network, run } = hre;
  const { deploy, log } = deployments;
  const { deployer } = await getNamedAccounts();

  // ──────────────────────────────────────────────────────────────
  // Read thresholds from network config or env
  // ──────────────────────────────────────────────────────────────
  type Thr = { t1?: number | string | bigint; t2?: number | string | bigint };
  const fromNet: Thr | undefined = (network.config as any)?.accessThresholds;

  const parseBig = (v: any): bigint | undefined => {
    if (v === undefined || v === null || v === "") return undefined;
    try {
      // accept number | string | bigint
      if (typeof v === "bigint") return v;
      if (typeof v === "number") return BigInt(v);
      if (typeof v === "string") return BigInt(v.trim());
      return undefined;
    } catch {
      return undefined;
    }
  };

  let t1: bigint | undefined = parseBig(fromNet?.t1);
  let t2: bigint | undefined = parseBig(fromNet?.t2);

  // ENV overrides / fallback
  const envPair = (process.env.ACCESS_THRESHOLDS || "").trim();
  if (envPair) {
    const [a, b] = envPair.split(",").map((s) => s?.trim());
    if (a) t1 = parseBig(a);
    if (b) t2 = parseBig(b);
  }
  if (process.env.ACCESS_T1) t1 = parseBig(process.env.ACCESS_T1);
  if (process.env.ACCESS_T2) t2 = parseBig(process.env.ACCESS_T2);

  // Default fallback
  if (t1 === undefined || t2 === undefined) {
    log("⚠️ Thresholds not fully specified; using fallback T1=10, T2=20");
    if (t1 === undefined) t1 = 10n;
    if (t2 === undefined) t2 = 20n;
  }

  // Validate
  const U64_MAX = (1n << 64n) - 1n;
  const ok = (x: bigint) => x > 0n && x <= U64_MAX;
  if (!ok(t1!) || !ok(t2!)) {
    throw new Error(`Invalid thresholds: T1=${t1?.toString()} T2=${t2?.toString()} (must be 1..2^64-1)`);
  }
  if (t2! <= t1!) {
    throw new Error(`Invalid thresholds order: require T2 > T1 (got T1=${t1?.toString()} T2=${t2?.toString()})`);
  }

  log(`\n🚀 Deploying PrivateAccessLevel from ${deployer} on ${network.name}...`);
  log(`   Using thresholds: T1=${t1!.toString()}  T2=${t2!.toString()}`);

  const deployed = await deploy("PrivateAccessLevel", {
    from: deployer,
    args: [t1!, t2!],
    log: true,
    waitConfirmations: network.live ? 3 : 1,
  });

  log(`✅ PrivateAccessLevel deployed at: ${deployed.address}`);

  // ──────────────────────────────────────────────────────────────
  // Optional: Etherscan verification (best-effort)
  // ──────────────────────────────────────────────────────────────
  if (network.live) {
    try {
      await run("verify:verify", {
        address: deployed.address,
        constructorArguments: [t1!.toString(), t2!.toString()],
      });
      log("🔎 Verified on block explorer (if supported).");
    } catch (e: any) {
      const msg = e?.message || String(e);
      if (!msg.includes("Already Verified")) {
        log(`⚠️ Verification skipped: ${msg}`);
      } else {
        log("ℹ️ Already verified.");
      }
    }
  }
};

export default func;
func.id = "deploy_private_access_level"; // unique id to avoid re-execution
func.tags = ["PrivateAccessLevel", "Access", "FHEVM"];
