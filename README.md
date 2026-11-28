# Reactive Omni Stop-Loss Guard (`$5,500 USD` Reactive Omni Buildathon)

Event-driven cross-chain Stop-Loss & Take-Profit protection powered by **Reactive Network v2 (`SYSTEM 0x8888...8888` & `requestCallbackV_1_0`)** — zero off-chain keeper bots.

Track: **Set It and Forget It** (`Ethereum Sepolia 11155111` <-> `Reactive Lasna 5318007`)

## Cross-Chain Architecture

1. **`OriginPriceFeed` (Ethereum Sepolia `11155111`):** Emits `PriceUpdated(pair, priceE8, timestamp)`.
2. **`ReactiveStopLossManager` (Reactive Lasna `5318007`):** Subscribes to both `DestinationVault.OrderCreated` and `OriginPriceFeed.PriceUpdated` via `ISystemContract(0x8888888888888888888888888888888888888888)`. When a newly created order lands on Sepolia, `react(LogRecord)` automatically arms a bounded guard rule (`MAX_RULES_PER_PAIR = 32`). When `PriceUpdated` breaches `stopLossE8` or `takeProfitE8`, it disarms the rule and dispatches `requestCallbackV_1_0` (`gasLimit = 1_000_000`) to Sepolia.
3. **`DestinationVault` (Ethereum Sepolia `11155111`):** Non-reentrant destination vault verifying both `msg.sender == 0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4` (Sepolia Callback Proxy) and `senderRvmId == address(ReactiveStopLossManager)` (injected first 160 bits), executing `executeProtection(...)` and emitting `ProtectionExecuted(orderId, execPriceE8, triggerType)`.

## Verified Live Testnet Deployment & Full-Loop Proof

- **Deployer / Demo EOA:** `0xfe1d01d06A91696B849BA76d6acEAEB06761dD87`
- **`OriginPriceFeed` (Ethereum Sepolia):** [`0x1061c96e6a3e5E6f921A096C8996cC577C91f676`](https://sepolia.etherscan.io/address/0x1061c96e6a3e5E6f921A096C8996cC577C91f676) (Deploy TX: [`0xfa750f7ccfb114c6a635487a4f781c34a41fe51fcf7a8d889c8f1039bfa9b2b2`](https://sepolia.etherscan.io/tx/0xfa750f7ccfb114c6a635487a4f781c34a41fe51fcf7a8d889c8f1039bfa9b2b2))
- **`ReactiveStopLossManager` (Reactive Lasna `5318007`):** [`0x9a6133cd9A386Ca7df82985FB3644A5bB337b94c`](https://lasna.reactscan.net/address/0x9a6133cd9A386Ca7df82985FB3644A5bB337b94c) (Deploy TX: `0xf4e588683328c1b9608491f36a870ee9397ab41f476aea1ea2e97fb57e566212` | Reserve TX: `0xcd8e0a02f9c9b8c0f4cbe3904d217b9af1bbd2fa48da553c6fe4e67cfff1cd87` | Configure Dest TX: `0xd184cb4c21ef087641dd3bc672cdd155270105153236e63573572bf166a579ab`)
- **`DestinationVault` (Ethereum Sepolia):** [`0x7F62B52e133375B94eBbF24028E7B677D483b37e`](https://sepolia.etherscan.io/address/0x7F62B52e133375B94eBbF24028E7B677D483b37e) (Deploy TX: [`0xeb0aa0e5c90849dc076190e4b9aa90398b85eddf61176ad646df57864f468710`](https://sepolia.etherscan.io/tx/0xeb0aa0e5c90849dc076190e4b9aa90398b85eddf61176ad646df57864f468710) | Reserve TX: [`0xb3dfe0e172909688756bdee4fd9d25b587096da4e4fd199ba6489068298cfabe`](https://sepolia.etherscan.io/tx/0xb3dfe0e172909688756bdee4fd9d25b587096da4e4fd199ba6489068298cfabe))
- **End-to-End Cross-Chain Trigger & Settlement (`17.18s` measured callback latency):**
  1. `OrderCreated` (Sepolia Order #1, SL `$2,400`, TP `$3,200`): [`0x05fdaba42822e364facbec6de78b0978c97b41d3ee4d1cab7de861c30892a088`](https://sepolia.etherscan.io/tx/0x05fdaba42822e364facbec6de78b0978c97b41d3ee4d1cab7de861c30892a088) -> Reactive Lasna `getRuleCount()` synced to `1` in `< 3s`.
  2. `PriceUpdated` (`$2,320` stop-loss trigger on `OriginPriceFeed`): [`0x909e385bd9de92008328b3681df7992cf7ee123805d3b6022ef6e31631028f6c`](https://sepolia.etherscan.io/tx/0x909e385bd9de92008328b3681df7992cf7ee123805d3b6022ef6e31631028f6c)
  3. `ProtectionExecuted` (`DestinationVault.executeProtection` via Sepolia Callback Proxy `0xAa14...23b4`): [`0x5f9193bec1d077f324d38be2a630ded302e3931c437ab459d7617c456a85dc01`](https://sepolia.etherscan.io/tx/0x5f9193bec1d077f324d38be2a630ded302e3931c437ab459d7617c456a85dc01)

## Demo Video

- Walkthrough MP4 (`< 3 min`, 720p H.264): [`demo/reactive-omni-demo.mp4`](demo/reactive-omni-demo.mp4)

## Compile, Test & Deploy

```bash
npm install
npm test
node scripts/deploy.mjs
```
