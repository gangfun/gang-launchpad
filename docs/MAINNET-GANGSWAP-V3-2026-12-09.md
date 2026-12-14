# 主网记录 · Multi-Quote GangSwap v3 与 Pad 3.0 升级（2026-12-09）

- 网络：BNB Smart Chain 主网（chain ID `56`）。
- 构建基线：`6d00353`（PR #224 + PR #225）。
- Safe 多签：`0x2866369F7acEFC9760bdE7779362fae5cD68B41E`。
- 所有新部署合约均已在 BscScan（Etherscan v2 API）完成源码验证。

## 1. GangSwap v3 核心合约部署（`gangswap/script/DeployGangSwapV3.s.sol`）

| 合约 | 地址 | 交易哈希 |
|---|---|---|
| `GangSwapV3Migrator` | `0x1C8F7C998d6908B6DC6bDFA8cd73420E5d21D70C` | [`0x298235171de28d4f4d8f0591387fadcb2352c09000afe57f8c60db5e8c956215`](https://bscscan.com/tx/0x298235171de28d4f4d8f0591387fadcb2352c09000afe57f8c60db5e8c956215) |
| `GangSwapV3Boost` | `0x668a90cdAdD6D3AF25C75e45F54Da6549C6eeB71` | [`0x52c4d0dfc3a6ffc90d25e93971bf1f1ef6d5c0f655ec6389716af269b9892abd`](https://bscscan.com/tx/0x52c4d0dfc3a6ffc90d25e93971bf1f1ef6d5c0f655ec6389716af269b9892abd) |
| `GangSwapV3Fees` | `0x4749E94dDE232d30f5dce06E4B06bCC64744B440` | [`0xd63ae60735bfe55e6018cc2dd7453fde3146868d6e7477f2b5ba4a18d1f3ac6a`](https://bscscan.com/tx/0xd63ae60735bfe55e6018cc2dd7453fde3146868d6e7477f2b5ba4a18d1f3ac6a) |
| `GangSwapV2Factory` (v3) | `0x16c98160ECF91edb2fF437114e2C35f7F325F395` | [`0x2f815d5c595fb1e8bb482175acd321ccfda0b3902905cd535105dc12488b5c86`](https://bscscan.com/tx/0x2f815d5c595fb1e8bb482175acd321ccfda0b3902905cd535105dc12488b5c86) |
| `GangSwapV2Router` (v3) | `0xA6Fc5DDeDf214340c07c54Eea344fDb013e0255E` | [`0x127694ff4d59884b1661606bf1aebea0e99d5cdbbb66f9e4728c290b563288c4`](https://bscscan.com/tx/0x127694ff4d59884b1661606bf1aebea0e99d5cdbbb66f9e4728c290b563288c4) |

- 链上校验：`DeployGangSwapV3.check(migrator, router)` 通过；`router.WETH() == WBNB (0xbb4C…095c)`；`factory.INIT_CODE_PAIR_HASH() == 0x7d0ae8a9907b33dcd44d9c41729c9d2921dab9e5a948210209b1e2a61646904c`。

## 2. GangLaunchpad 3.0 新实现与模块部署（`script/UpgradeGangLaunchpad3.s.sol`）

| 合约 | 地址 | 交易哈希 |
|---|---|---|
| `GangLaunchpad3` (新实现) | `0x8224A291f7fE5fb231822b879B30fDbC569aC8be` | [`0x6a17a8c2a4c801e39c98b09cb8e3a98d1755c5adcab021360acd060febb7e008`](https://bscscan.com/tx/0x6a17a8c2a4c801e39c98b09cb8e3a98d1755c5adcab021360acd060febb7e008) |
| `Pad3Module` | `0xCd7519CFD39297C70731e7D88ca64a3641304aD4` | [`0xff4aafa07b9d3a3cf55b6d8a984cde9af9749bd673378546fa7e335701a60842`](https://bscscan.com/tx/0xff4aafa07b9d3a3cf55b6d8a984cde9af9749bd673378546fa7e335701a60842) |
| `Pad3GangSwapModule` | `0xFF9670326c5E794d9d1f99B10C354E95de248393` | [`0x9a7b27e1b4504a74b0bdf3ea4e747a082b09eaffbf9ee60c3f86194d9091b100`](https://bscscan.com/tx/0x9a7b27e1b4504a74b0bdf3ea4e747a082b09eaffbf9ee60c3f86194d9091b100) |
| `CurveLogic3` | `0x242340aE86E73f2D0425fDe620363f56eA71bB1b` | [`0x6406921899bf9f58ecfce9eb41d5215ae3ac105d4f9e35d710ddfb7f2a18e378`](https://bscscan.com/tx/0x6406921899bf9f58ecfce9eb41d5215ae3ac105d4f9e35d710ddfb7f2a18e378) |
| `Pad3FlyModule` | `0x2dD81d6257a77F415398ae940a556cC68e385ddf` | [`0xe36a7b2e467dcd25fa688873e0c842d1d41159806c331a08c557eaad844d0b6d`](https://bscscan.com/tx/0xe36a7b2e467dcd25fa688873e0c842d1d41159806c331a08c557eaad844d0b6d) |
| `Pad3GradModule` | `0x099f4aBd45d878B7a57Ae3a756EAd654B048f63F` | [`0x2c960603ab9ddb99fc0c1c84a87d90cd1cd07a70f12b58524bf78d97468e1d59`](https://bscscan.com/tx/0x2c960603ab9ddb99fc0c1c84a87d90cd1cd07a70f12b58524bf78d97468e1d59) |
| `Pad3ArenaModule` | `0x8623949921175d62f026f4ea800bfbea8aef86ab` | [`0x0f99a164206431eff45e06a88154043ce728549e71517c14ec1bed6bd88182dc`](https://bscscan.com/tx/0x0f99a164206431eff45e06a88154043ce728549e71517c14ec1bed6bd88182dc) |
| `FlywheelLogic` | `0x16860aa83dde413955f894934d17319e9b95a172` | [`0x3228eb55a622f35d0d35a8a2fbccb913055673cc5b94fbaddb229f3635a35abd`](https://bscscan.com/tx/0x3228eb55a622f35d0d35a8a2fbccb913055673cc5b94fbaddb229f3635a35abd) |
| `FlywheelPostLogic` | `0x1d87234a0b4d373fa8d24b0493661a19453f2949` | [`0xef9440723cb35056528d940fd9874ecaf2f1406ccf4bf90106e226d84ee9a99d`](https://bscscan.com/tx/0xef9440723cb35056528d940fd9874ecaf2f1406ccf4bf90106e226d84ee9a99d) |
| `FairLogic` | `0x354018d33462a28e91de2d80bf208ae957923a1a` | [`0x2253b2f59293a17f780b2202d3721932760e0022a729e45aed495a91ad5a801d`](https://bscscan.com/tx/0x2253b2f59293a17f780b2202d3721932760e0022a729e45aed495a91ad5a801d) |

## 3. Safe 多签批次与执行状态

| 批次 | 文件 | SHA-256 | 内容 | 状态 |
|---|---|---|---|---|
| **批次 A**（升级 + 白名单授权） | `docs/MAINNET-GANGSWAP-V3-BATCH-A-UPGRADE-LIST-2026-12-09.json` | `755a8a1bce425bc5198d253058eae5eba7e6e84adf53ff7c6ed8ba841e7aa828` | 1. `ProxyAdmin.upgradeAndCall(pad3, 0x8224…c8be, "")`<br>2. `v3Migrator.addLaunchpad(pad3)`<br>3. `bucket.setOperator(v3Fees, true)` | **已上链执行**（Safe nonce `73`，区块 `139326304` 校验通过） |
| **批次 B**（正式开启 v3） | `docs/MAINNET-GANGSWAP-V3-BATCH-B-OPEN-2026-12-09.json` | `da497b89a34d655194106b0a05a5f6362291e6799edfffa7486cab062aba34e0` | 1. `pad3.setGangSwapDefaultMigrator(0x1C8F…D70C)` | 待链下服务全部就绪后签发 |
| **紧急关闭**（备用） | `docs/MAINNET-GANGSWAP-V3-BATCH-CLOSE-2026-12-09.json` | `0b5a61a7502f6cc1acd7671927375267722e2d9ddc1532ff332f7beb587d713f` | 1. `pad3.setGangSwapDefaultMigrator(0x0)` | 备用 |

### 批次 A 上链后校验（区块 `139326304`）

- `pad3` 实现槽位：`0x8224A291f7fE5fb231822b879B30fDbC569aC8be`
- `v3Migrator.launchpads(pad3)`：`true`
- `bucket.operators(v3Fees)`：`true`
- `pad3.gangSwapDefaultMigrator()`：`0x0000000000000000000000000000000000000000`（尚未对外开放）
- `pad3.gangSwapMigrator()`：`0xAEFD8822DB56D81d809f693678f4Dfc929175b12`（WBNB v2 不受影响）
- `pad3.gangSwapMigratorFor(GANG)`：`0x9BaFDE820C834bc5EccF7E98345e9DeBd87D3C5C`（GANG v2 不受影响）
- `pad3.gangSwapAnyQuoteConfig()`：`(false, 20 ether)`（Phase 1 白名单模式）

> 注意：主网 `QuoteRegistry`（`0x8b93919862830ea6A720B28C7D0C42fCbb849F17`）当前已上架 `USDT`、`USDC`、`USD1`、`ANTB`（`isQuoted = true, gradAmt = 0`）。签发批次 B 后，这 4 个计价币将立即可在 GangSwap v3 通过 `--ref-pool` 动态定价建币，因此在签发批次 B 前需确保链下 Keeper / 索引器 / 前端 / CLI 已接入上述 5 个 v3 地址及 v3 Boost / Fees 接口变更。
