# 主网记录 · GangSwap v2

- 日期：2026-12-02（Asia/Shanghai）
- 网络：BSC 主网（56）
- 对接说明：`docs/GANGSWAP-INTEGRATION.md`（v2 一节）
- 状态：**v2 已开放：之后创建的 GangSwap 币使用 v2**（`gangSwapMigrator()` = `0xAEFD8822DB56D81d809f693678f4Dfc929175b12`）。已有的币不受影响，始终使用创建时的版本。

## 第 1 步：部署

代码：`feat/gangswap-v2` `8b4369f`（`gangswap/src` 与 `8074cb3` 相同），干净检出后 `forge build --root gangswap --force`；gangswap 测试 326 通过、1 跳过（主网 fork 测试，单独运行通过）。pair 的 init code hash `0x7d0ae8a9907b33dcd44d9c41729c9d2921dab9e5a948210209b1e2a61646904c`，与 BSC 测试网的 v2 相同。部署钱包 `0x4EEdcDF5fab775e10C0D09951b6F59Ab81ba19d3`，gas price 0.05 gwei，先模拟后广播，五笔全部成功。

| 合约 | 地址 | 交易 | 区块 | gas |
|---|---|---|---|---|
| GangSwapV2Migrator | [`0xAEFD8822DB56D81d809f693678f4Dfc929175b12`](https://bscscan.com/address/0xAEFD8822DB56D81d809f693678f4Dfc929175b12) | `0x472b03ed8a48cc2044e5e041cc4d54a3461b0e511b91a02dd0f6f2f87b8e2b88` | 136846398 | 1,012,592 |
| GangSwapV2Boost | `0xAb952B1dc9c9A49d4e4e1B19de475737F1103cb6` | `0x849bdc465f40b0388f08c68ff74c79064ef870080759d0e48a80827c4efa97bf` | 136846403 | 935,782 |
| GangSwapV2Fees | `0xF26a127b7ae75F9cFb1fb76E8BfD31E8d96edC84` | `0xc0152ebbde87e67482a31b9174ccd6cdf2527db375909d752d49bfce6385af4f` | 136846408 | 1,103,857 |
| GangSwapV2Factory | `0x9FAE6b2e1E8c2D6dDCfB5aC0fcA355d9d4D85778` | `0x4d0892c01f969ff1d5b5f7f3bbc95474d78a2fadf1d4c60c7646c5b8e99277ad` | 136846411 | 2,681,820 |
| GangSwapV2Router | `0x4e3Cb8c1974F49ac4DdD1747eaA59f8f6Fe7DABb` | `0x16db8d7cbfe2ff0e176f64b4318747b168f39707103b624e21a072e25e7e00ac` | 136846415 | 2,919,287 |

### 链上核对

- `DeployGangSwapV2` 的 `check(migrator, router)` 通过：migrator 的 owner = Safe `0x2866369F7acEFC9760bdE7779362fae5cD68B41E`，`wired()` = true，fees 指向 pad 的 fee bucket `0xB8C4B68a62513240A5e44EFd78fFc35ac25bA21b`，router 的 init code hash 与 factory 一致。
- `OpenGangSwapV2`（`GANGSWAP_STEP=list`、`GANGSWAP_REPLACE=true`，`GANGSWAP_DEPLOY_TXS` = 上表五笔，按表里的顺序）通过：五个合约的代码和创建交易与本次构建逐字节一致；模拟中完成一个币的创建、毕业、回购、交易和手续费分配。
- factory 没有 pair；pad 未登记；fees 还不是 bucket operator。
- 五个合约的源码都已在 BscScan 验证。

## 第 2 步：登记

Safe `0x2866369F7acEFC9760bdE7779362fae5cD68B41E` nonce 65，交易 `0xecea55539d7513373646dab958921898e0963d55be3b4f5f29e1e0df9d1610d6`（区块 136949565），批次由 `OpenGangSwapV2` 的 `list` 生成：

1. migrator `addLaunchpad(0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29)`
2. bucket `setOperator(0xF26a127b7ae75F9cFb1fb76E8BfD31E8d96edC84, true)`

执行后核对：`launchpads(pad)` = true；bucket `operators(v2 fees)` = true；v1 fees `0xa9D9a67D724d487f843d37db92162F6728c58900` 仍是 operator；pad 的 `gangSwapMigrator()` 仍是 v1。

## 第 3 步：切换

批次由 `OpenGangSwapV2` 的 `open`（`GANGSWAP_REPLACE=true`）在主网当前状态上生成，签名前重新生成。

- Safe nonce 66，交易 `0x62c0354c065b846852072aed6a4c4e68a2eff84b29eb05087c019597d00b9491`（区块 136969621）：`setGangSwapMigrator(0x22e13298D48100420F2F386D70D18E498161B20b)`，把 v1 重新设了一次，状态不变。
- Safe nonce 67，交易 `0x550d793e700e531783c5ec7c5de4da03cf26042807d2a598329119e19c9a8169`（区块 136973800）：`setGangSwapMigrator(0xAEFD8822DB56D81d809f693678f4Dfc929175b12)`。

执行后核对：`gangSwapMigrator()` = v2 migrator。已有的币不变，始终使用创建时的版本；v1 fees 仍是 bucket operator。回滚：`setGangSwapMigrator(0x22e13298D48100420F2F386D70D18E498161B20b)`，只影响之后创建的币。
