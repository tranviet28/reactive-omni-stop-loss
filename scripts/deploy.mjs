import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { Contract, ContractFactory, JsonRpcProvider, Wallet, ZeroAddress, formatEther, parseEther } from 'ethers';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PROJECT_ROOT = path.resolve(__dirname, '..');
const WORKSPACE_SECRETS = path.resolve(PROJECT_ROOT, '..', '..', '.secrets.local');
const require = createRequire(import.meta.url);
const solc = require('solc');

const SEPOLIA_CHAIN_ID = 11155111;
const SEPOLIA_RPC = process.env.SEPOLIA_RPC || 'https://ethereum-sepolia-rpc.publicnode.com';
const SEPOLIA_CALLBACK_PROXY = '0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4';

const LASNA_CHAIN_ID = 5318007;
const LASNA_RPC = process.env.LASNA_RPC || 'https://lasna-rpc.rnk.dev/';
const LASNA_SYSTEM_CONTRACT = '0x8888888888888888888888888888888888888888';

function loadKey() {
  if (process.env.DEPLOYER_KEY && /^0x[0-9a-fA-F]{64}$/.test(process.env.DEPLOYER_KEY.trim())) {
    return process.env.DEPLOYER_KEY.trim();
  }
  for (const p of [path.join(PROJECT_ROOT, '.env'), WORKSPACE_SECRETS]) {
    if (!fs.existsSync(p)) continue;
    const raw = fs.readFileSync(p, 'utf8');
    const m = raw.match(/^(?:TESTNET_PRIVATE_KEY|DEPLOYER_KEY)=(.+)$/m);
    if (m && /^0x[0-9a-fA-F]{64}$/.test(m[1].trim())) return m[1].trim();
  }
  throw new Error('TESTNET_PRIVATE_KEY or DEPLOYER_KEY not found in .env or .secrets.local');
}

function compileAll() {
  const src = fs.readFileSync(path.join(PROJECT_ROOT, 'contracts', 'ReactiveStopLossGuard.sol'), 'utf8');
  const input = {
    language: 'Solidity',
    sources: { 'ReactiveStopLossGuard.sol': { content: src } },
    settings: {
      optimizer: { enabled: true, runs: 200 },
      outputSelection: { '*': { '*': ['abi', 'evm.bytecode.object'] } },
    },
  };
  const out = JSON.parse(solc.compile(JSON.stringify(input)));
  const errors = (out.errors || []).filter((e) => e.severity === 'error');
  if (errors.length > 0) throw new Error(errors.map((e) => e.message).join('\n'));
  return out.contracts['ReactiveStopLossGuard.sol'];
}

async function main() {
  const key = loadKey();
  const sep = new JsonRpcProvider(SEPOLIA_RPC);
  const lasna = new JsonRpcProvider(LASNA_RPC);
  const wSep = new Wallet(key, sep);
  const wLasna = new Wallet(key, lasna);

  const [sepBal, lasnaBal] = await Promise.all([
    sep.getBalance(wSep.address),
    lasna.getBalance(wLasna.address),
  ]);
  console.log('DEPLOYER:', wSep.address);
  console.log('SEPOLIA_ETH:', formatEther(sepBal), '| LASNA_LREACT:', formatEther(lasnaBal));
  if (sepBal < parseEther('0.01') || lasnaBal < parseEther('0.3')) {
    throw new Error('Insufficient gas on Sepolia or Reactive Lasna');
  }

  const compiled = compileAll();
  const pairAddr = '0x0000000000000000000000000000000000000001';

  // 1. Deploy (or reuse) OriginPriceFeed on Ethereum Sepolia
  let feedAddr = process.env.REUSE_ORIGIN_FEED;
  let feedTx = process.env.REUSE_ORIGIN_FEED_TX || null;
  let feed;
  if (feedAddr) {
    feed = new Contract(feedAddr, compiled.OriginPriceFeed.abi, wSep);
    console.log('REUSED_ORIGIN_PRICE_FEED:', feedAddr);
  } else {
    const feedFactory = new ContractFactory(compiled.OriginPriceFeed.abi, compiled.OriginPriceFeed.evm.bytecode.object, wSep);
    feed = await feedFactory.deploy();
    await feed.waitForDeployment();
    feedAddr = await feed.getAddress();
    feedTx = feed.deploymentTransaction()?.hash;
    console.log('ORIGIN_PRICE_FEED:', feedAddr, 'TX:', feedTx);
  }

  // 2. Deploy ReactiveStopLossManager on Reactive Lasna (5318007) FIRST so DestinationVault binds its address
  const feeData = await lasna.getFeeData();
  const minTip = feeData.maxPriorityFeePerGas && feeData.maxPriorityFeePerGas > 1_000_000_000n ? feeData.maxPriorityFeePerGas : 2_000_000_000n;
  const maxFee = feeData.maxFeePerGas && feeData.maxFeePerGas > 120_000_000_000n ? feeData.maxFeePerGas : 120_000_000_000n;
  const lasnaGas = { maxPriorityFeePerGas: minTip, maxFeePerGas: maxFee };

  const mgrFactory = new ContractFactory(compiled.ReactiveStopLossManager.abi, compiled.ReactiveStopLossManager.evm.bytecode.object, wLasna);
  const mgr = await mgrFactory.deploy(SEPOLIA_CHAIN_ID, feedAddr, SEPOLIA_CHAIN_ID, ZeroAddress, {
    value: parseEther('0.05'),
    ...lasnaGas,
  });
  await mgr.waitForDeployment();
  const mgrAddr = await mgr.getAddress();
  const mgrTx = mgr.deploymentTransaction()?.hash;
  console.log('REACTIVE_MANAGER:', mgrAddr, 'TX:', mgrTx);

  // Fund manager reserves on SYSTEM (0x8888...8888) so subscriptions & react() execution activate
  const payAbi = ['function depositTo(address) payable', 'function reserves(address) view returns (uint256)', 'function debt(address) view returns (uint256)'];
  const sysContract = new Contract(LASNA_SYSTEM_CONTRACT, payAbi, wLasna);
  const fundMgrTx = await sysContract.depositTo(mgrAddr, { value: parseEther('0.25'), ...lasnaGas });
  await fundMgrTx.wait();
  console.log('LASNA_RESERVE_TX:', fundMgrTx.hash, 'reserves:', (await sysContract.reserves(mgrAddr)).toString());

  // 3. Deploy DestinationVault on Ethereum Sepolia bound to mgrAddr & fund Sepolia Callback Proxy reserves
  const vaultFactory = new ContractFactory(compiled.DestinationVault.abi, compiled.DestinationVault.evm.bytecode.object, wSep);
  const vault = await vaultFactory.deploy(SEPOLIA_CALLBACK_PROXY, mgrAddr, { value: parseEther('0.002') });
  await vault.waitForDeployment();
  const vaultAddr = await vault.getAddress();
  const vaultTx = vault.deploymentTransaction()?.hash;
  console.log('DESTINATION_VAULT:', vaultAddr, 'TX:', vaultTx);

  const cbProxy = new Contract(SEPOLIA_CALLBACK_PROXY, payAbi, wSep);
  const fundVaultTx = await cbProxy.depositTo(vaultAddr, { value: parseEther('0.005') });
  await fundVaultTx.wait();
  console.log('SEPOLIA_RESERVE_TX:', fundVaultTx.hash, 'reserves:', (await cbProxy.reserves(vaultAddr)).toString());

  // 4. Bind DestinationVault on ReactiveStopLossManager & subscribe to OrderCreated
  const cfgTx = await mgr.configureDestination(SEPOLIA_CHAIN_ID, vaultAddr, lasnaGas);
  await cfgTx.wait();
  console.log('CONFIGURE_DEST_TX:', cfgTx.hash);

  // 5. Create Order #1 on DestinationVault (SL $2,400, TP $3,200) -> poll Lasna mgr.getRuleCount()
  const createTx = await vault.createOrder(pairAddr, parseEther('1.0'), 240000000000n, 320000000000n);
  const createRec = await createTx.wait();
  console.log('ORDER_CREATED_TX:', createTx.hash, 'block:', createRec?.blockNumber);

  let armedRules = 0n;
  for (let i = 0; i < 20; i++) {
    await new Promise((r) => setTimeout(r, 3000));
    armedRules = await mgr.getRuleCount();
    console.log(`RULE_SYNC_POLL ${i}: ruleCount=${armedRules}`);
    if (armedRules >= 1n) break;
  }
  if (armedRules === 0n) {
    console.log('Fallback manual armRule...');
    const armTx = await mgr.armRule(SEPOLIA_CHAIN_ID, vaultAddr, 1n, pairAddr, 240000000000n, 320000000000n, lasnaGas);
    await armTx.wait();
  }

  // 6. Trigger Stop-Loss on OriginPriceFeed ($2,320 <= $2,400) & measure cross-chain callback arrival
  const t0 = Date.now();
  const pushTx = await feed.pushPrice(pairAddr, 232000000000n);
  const pushReceipt = await pushTx.wait();
  console.log('ORIGIN_TRIGGER_TX:', pushTx.hash, 'block:', pushReceipt?.blockNumber);

  let callbackTx = null;
  let elapsedMs = null;
  const startBlock = pushReceipt?.blockNumber ?? (await sep.getBlockNumber());
  for (let i = 0; i < 30; i++) {
    await new Promise((r) => setTimeout(r, 3000));
    const ord = await vault.orders(1n);
    const logs = await vault.queryFilter(vault.filters.ProtectionExecuted(), startBlock, 'latest');
    if (!ord.active || logs.length > 0) {
      callbackTx = logs[0]?.transactionHash ?? 'confirmed_inactive';
      elapsedMs = Date.now() - t0;
      console.log('CALLBACK_EXECUTED_TX:', callbackTx, 'elapsedMs:', elapsedMs);
      break;
    }
  }

  const out = {
    deployer: wSep.address,
    originChainId: SEPOLIA_CHAIN_ID,
    reactiveChainId: LASNA_CHAIN_ID,
    callbackProxy: SEPOLIA_CALLBACK_PROXY,
    systemContract: LASNA_SYSTEM_CONTRACT,
    contracts: {
      OriginPriceFeed: feedAddr,
      DestinationVault: vaultAddr,
      ReactiveStopLossManager: mgrAddr,
    },
    transactions: {
      deployOriginFeed: feedTx,
      deployDestinationVault: vaultTx,
      deployReactiveManager: mgrTx,
      fundLasnaReserves: fundMgrTx.hash,
      fundSepoliaReserves: fundVaultTx.hash,
      configureDestination: cfgTx.hash,
      createOrder: createTx.hash,
      originTriggerPushPrice: pushTx.hash,
      destinationCallbackExecuted: callbackTx,
    },
    callbackLatencyMs: elapsedMs,
    deployedAt: new Date().toISOString(),
  };
  fs.writeFileSync(path.join(PROJECT_ROOT, 'deployment.local.json'), JSON.stringify(out, null, 2));
  console.log('DEPLOYMENT_SUMMARY:', JSON.stringify(out));
}

main().catch((e) => { console.error(e); process.exit(1); });
