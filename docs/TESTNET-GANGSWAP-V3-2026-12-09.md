# 测试网记录 · Multi-Quote GangSwap v3 与 Pad 3.0 升级（2026-12-09）

- 网络：BNB Smart Chain 测试网 Chapel（chain ID `97`）。
- 构建基线：`a9cef3f`（PR #224），叠加 `script/OpenGangSwapV3.s.sol` 的 `forge script` 演练修复。
- 广播参数：legacy 交易，gas price `100000000` wei（`0.1 gwei`）。

## 1. 部署、升级与开启记录

| 步骤 / 合约 | 地址 | 交易哈希 |
|---|---|---|
| `GangSwapV3Migrator` | `0xd1Ff119aB9CE8641eFbC07Aa8d46AFE26fd89423` | [`0xad10aecbd82b01efa25f98fadb8a4d5e24dbf053619779af6660011cd460c085`](https://testnet.bscscan.com/tx/0xad10aecbd82b01efa25f98fadb8a4d5e24dbf053619779af6660011cd460c085) |
| `GangSwapV3Boost` | `0x82E7860A3D2c350AC039F6106aA61BBbf28e174E` | [`0x36195b7188f12241d0382dbc4626fac6c786689f0d0864024437500dd9d63216`](https://testnet.bscscan.com/tx/0x36195b7188f12241d0382dbc4626fac6c786689f0d0864024437500dd9d63216) |
| `GangSwapV3Fees` | `0x0AE1031e752Af587887eABf82B1be109870087b2` | [`0x572beb805e64726cfff9ae0d68f0b7f7d7dfcfae339a94bd298c71f89ab74732`](https://testnet.bscscan.com/tx/0x572beb805e64726cfff9ae0d68f0b7f7d7dfcfae339a94bd298c71f89ab74732) |
| `GangSwapV2Factory` (v3) | `0x3898b3a0298420BDFa5Aa61c745a95c560254881` | [`0x766e0cc4c3e68d7fa7c6588a4c919afeac31b395638b17e1167c99e5c5941803`](https://testnet.bscscan.com/tx/0x766e0cc4c3e68d7fa7c6588a4c919afeac31b395638b17e1167c99e5c5941803) |
| `GangSwapV2Router` (v3) | `0x159D6a06C87FD40BA28885a73346018a63b72bb5` | [`0xed29fee2be112402d50b9f3df09dbc11680eff4c96c7f5e4bc2b0e9c7f14441a`](https://testnet.bscscan.com/tx/0xed29fee2be112402d50b9f3df09dbc11680eff4c96c7f5e4bc2b0e9c7f14441a) |
| Pad 3.0 升级（新实现 `0xFCd5626ad6594971764C943cf4137E57f80ea04d`） | `0x0508232833aE6849c03b28F7aA248BBd5cFCceE2` | [`0x025cbac9900c371ee9778c43bf7ef2a2efc3e725697c00ed5380fa047607d7c5`](https://testnet.bscscan.com/tx/0x025cbac9900c371ee9778c43bf7ef2a2efc3e725697c00ed5380fa047607d7c5) |
| `list`: `v3Migrator.addLaunchpad(pad3)` | `0xd1Ff119aB9CE8641eFbC07Aa8d46AFE26fd89423` | [`0x7f7d4aaac72cf4fc5acb1216f36a980a2df76dd400135741358f800000d0b465`](https://testnet.bscscan.com/tx/0x7f7d4aaac72cf4fc5acb1216f36a980a2df76dd400135741358f800000d0b465) |
| `list`: `bucket.setOperator(v3Fees, true)` | `0x5338c0BF41f72359e55d02b884ade94e1405C1aF` | [`0x88dfe3fc10fdced18f4b842fed9624b7272656eb88bb85fb1627ac5da23486dd`](https://testnet.bscscan.com/tx/0x88dfe3fc10fdced18f4b842fed9624b7272656eb88bb85fb1627ac5da23486dd) |
| `open`: `pad3.setGangSwapDefaultMigrator(v3Migrator)` | `0x0508232833aE6849c03b28F7aA248BBd5cFCceE2` | [`0x250faecb85a8f8712077f15ab4ac031de76256291f5d2d4725383902eb1d494d`](https://testnet.bscscan.com/tx/0x250faecb85a8f8712077f15ab4ac031de76256291f5d2d4725383902eb1d494d) |

### 升级与开启校验

- `DeployGangSwapV3.check(migrator, router)` 链上校验通过。
- `UpgradeGangLaunchpad3` 对存量 107 个代币（最新 25 个全量字段 + 全部 GangSwap/毕业奖励记录）升级前后回读一致。
- `OpenGangSwapV3` 在 `list` 与 `open` 执行前均完成完整预演：`QuoteRegistry(true, 0)` + `refPool` 动态定价 + `abcd` 靓号发币 → 毕业 → 40 步 Boost → Router Swap → 70/30 分成领取。
- 链上回读确认：
  - `gangSwapDefaultMigrator() == 0xd1Ff119aB9CE8641eFbC07Aa8d46AFE26fd89423`
  - `gangSwapMigrator() == 0x343767BE5FB3A0F5906788B56B7120bE508f2D1E`（原有 WBNB v2 不变）
  - `gangSwapMigratorFor(tGANG) == 0xb6669EBF864F0bFb95f94BCab94ff08Eedc34F1f`（原有 Test GANG v2 不变）
  - `gangSwapAnyQuoteConfig() == (false, 20 ether)`（Phase 1 白名单模式）

## 2. 链上多币种并行端到端验收（`script/GangSwapV3TestnetAcceptance.s.sol`，24 笔交易）

| 验收项 | 链上结果 |
|---|---|
| 测试报价币 A (`CV3QA`) | `0x70c10Ea935b6C2816E8C2cCF53F4Ce10caB1679C` |
| 测试报价币 B (`CV3QB`) | `0xf05ED6A30D66AFe0E459765ba020Ef54c115d80C` |
| 靓号代币 A (`createWithAgentWindow` + `createWithSalt`) | `0xF12d1EA5d41b525a5bFE9f7B77a19CC566d7AbCd` |
| 靓号代币 B (`createWithAgentWindow` + `createWithSalt`) | `0x1F7eB10B702D34619e21e5CB31111912c391abCd` |
| 共享 v3 Factory 毕业交易对 A / B | `0x5839A1c08258ac63181909aDF172c69755e22922` / `0x1D9930991c548b01c9a05960CfF0B8213d40a419`（`allPairsLength == 2`） |
| Boost 回购销毁 | `v3Boost.step(tokA)` / `step(tokB)` 均成功将代币打入 `0xdead` |
| 共享 Router 双币 Swap & 费桶分币种记账 | `bucket.accruedQuote(qA) = 0.284818181818181818`，`bucket.accruedQuote(qB) = 0.569636363636363637` |
| 单币紧急熔断与清理 | `setGangSwapQuoteBlocked(qA, true)` 仅关闭 `qA` 不影响 `qB`；验收后已解除熔断、下架两枚测试报价币，并恢复 `walletCapEnabled == true` |
