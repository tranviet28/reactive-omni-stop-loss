import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import solc from 'solc';

function compileContracts() {
  const src = readFileSync(new URL('../contracts/ReactiveStopLossGuard.sol', import.meta.url), 'utf8');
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
  assert.equal(errors.length, 0, JSON.stringify(errors));
  return out.contracts['ReactiveStopLossGuard.sol'];
}

test('compiles OriginPriceFeed, DestinationVault, and ReactiveStopLossManager cleanly', () => {
  const contracts = compileContracts();
  for (const name of ['OriginPriceFeed', 'DestinationVault', 'ReactiveStopLossManager']) {
    assert.ok(contracts[name], `missing ${name}`);
    assert.ok(contracts[name].evm.bytecode.object.length > 40, `empty bytecode for ${name}`);
    assert.ok(Array.isArray(contracts[name].abi));
  }
});

test('ReactiveStopLossManager and DestinationVault ABIs expose full lifecycle', () => {
  const compiled = compileContracts();
  const mgrFns = compiled.ReactiveStopLossManager.abi.filter((x) => x.type === 'function').map((x) => x.name);
  const mgrEvs = compiled.ReactiveStopLossManager.abi.filter((x) => x.type === 'event').map((x) => x.name);
  const vaultFns = compiled.DestinationVault.abi.filter((x) => x.type === 'function').map((x) => x.name);
  for (const fn of ['react', 'armRule', 'disarmRule', 'subscribeFeed']) assert.ok(mgrFns.includes(fn));
  for (const ev of ['Callback', 'RuleArmed', 'RuleDisarmed']) assert.ok(mgrEvs.includes(ev));
  for (const fn of ['createOrder', 'cancelOrder', 'executeProtection']) assert.ok(vaultFns.includes(fn));
});
