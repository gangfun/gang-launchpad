# 主网记录 · Pad 3.0 升级：GangSwap 按计价币开放（GANG）

- 网络：BNB Smart Chain 主网，chain ID 56。
- 代码：本分支的合约提交（Pad3GangSwapModule、按计价币的 GangSwap 版本位、擂台规则更新）。
- 测试网记录：`docs/TESTNET-PAD3-GANGSWAP-QUOTE-2026-12-07.md`。
- 广播使用 legacy 交易，gas price `50000000` wei（0.05 gwei）。部署记录在 `broadcast/UpgradeGangLaunchpad3.s.sol/56/` 和 `gangswap/broadcast/DeployGangSwapV2.s.sol/56/`。

## 规则

- GangSwap 的版本位按计价币分开。WBNB 继续用原来的版本位和入口，GANG 用 `setGangSwapMigratorFor` / `gangSwapMigratorFor`。
- 新入口 `createGangSwapQuoted` 和 `createGangSwapQuotedWithGradReward` 创建以 GANG 计价的 GangSwap 曲线。冲毕业奖励以曲线的计价币出资。
- 非 WBNB 计价币的毕业目标取 QuoteRegistry 里的固定数量，按所选 BNB 档位换算并在创建时锁定。没有固定数量时不能开放，也不能创建。关闭某个计价币不依赖它是否仍在 QuoteRegistry 上架。
- GANG 计价的 GangSwap 规则和 WBNB 版相同，单位换成 GANG：毕业进入该币自己的 GangSwap v2 交易对，之后回购；买卖各收 1% 手续费（GANG）；回购期间、最后一步后 60 秒内和其后第一次收取全归平台，之后 70% 归创建者、30% 归平台。
- 擂台：开放式擂台收官倒计时至少 10 分钟且不短于加时窗口；结算必须晚于最后一次分数变化；加时窗口内任何领先方变化都会延长结束时间；加时参数有下限（窗口 2 分钟、步长 1 分钟、至少 3 次）；每个擂台都绑定回购分账；已结束的一方卖出返回 `ArenaEnded`。擂台创建入口仍处于关闭状态。

## 第 1 步：部署（部署钱包，nonce 547–558）

Pad 3.0 新实现，`script/UpgradeGangLaunchpad3.s.sol`：

| 合约 | 地址 | 交易 | 区块 | gas |
|---|---|---|---|---|
| CurveLogic3 | `0x396d8746088c047f595119000b466001a5441f16` | `0xdda9fbae0f8870dd4483aa8a632d215627218f8b943e4ea7de877347f0bc5e3c` | 137957944 | 4,920,316 |
| Pad3FlyModule | `0x2df2954f2ebfbd38c5e96137aa1865571075d529` | `0x755f8d9d8a863e56943f5dc78bd27256930ab5c34b5474cfc120c6719713e048` | 137957946 | 4,816,091 |
| Pad3GradModule | `0x336be21c2c69a4b5a4e6bc5e9647092736ee4203` | `0x7eca3f8d4d7960a8e74cd2590fb4756876e52f6595092b735c656055f0f8d39e` | 137957948 | 2,099,195 |
| Pad3ArenaModule | `0xa7f47e7dec618ba3a076d436d21230963ed73d9d` | `0xcf860c0d3168868f2b55780f3cca469c11975334d31d4e9dd7136b955a3fa11b` | 137957950 | 3,052,569 |
| Pad3GangSwapModule | `0x36ca298f7f98d556caea5979b61668f4d177630e` | `0x1469ee2b8c35a0c5f4ff08c4d64ed710907d0cd26200f7c284c127530682ae5c` | 137957952 | 2,144,390 |
| Pad3Module | `0x7f2766ad087b3fdb7b42f573fe83c31da8c444a2` | `0x58777d14337364fa37f68a5ad923b23d958ba99bb78bf004c15cca7349ebe7c3` | 137957954 | 4,951,343 |
| GangLaunchpad3（实现） | `0x97BF804DA5Bc70C0C429ce2901AB17c6F3055915` | `0x1dbb97d9dc7403ae158df0858c0360e8ab87ebc6b7e7bda5893446b24fcd014d` | 137957957 | 4,984,294 |

GANG 计价的 GangSwap v2 合约组，`gangswap/script/DeployGangSwapV2.s.sol`，`GANGSWAP_QUOTE` = GANG `0x0c6302401aa5325c2e36f170f52c00b1d220b405`，owner 为平台 Safe，手续费池与 WBNB v2 相同：

| 合约 | 地址 | 交易 | 区块 | gas |
|---|---|---|---|---|
| GangSwapV2Migrator | `0x9BaFDE820C834bc5EccF7E98345e9DeBd87D3C5C` | `0x2dac2eb93034a0f099bf73daee0e5c0a53862856c3a5bf54bdfa3fe8cc826c2d` | 137958068 | 1,012,580 |
| GangSwapV2Boost | `0x39B0a809a84F80D7Dd1ac3074b493FC96e0Afc5c` | `0xa79efd086be2f3ffb7c8fccd7181ce04a2024b8a38646f0d5f54bc2c8ab275f7` | 137958070 | 935,770 |
| GangSwapV2Fees | `0x8392D62A9a26f29E4098E6241d04A7002C964b1a` | `0xeda07dbe66d4415d6f4d1106b227f52381fb4270583986bad1b97b543b192787` | 137958073 | 1,103,845 |
| GangSwapV2Factory | `0x1680eF4f7626F4EE8bEF67d5977da82993251484` | `0x368a0acd88192b4ce00c37a1005f1360826c08b96fa3859b13024bf4747b7087` | 137958075 | 2,681,808 |
| GangSwapV2Router | `0x259eeEBA195d0d28F76AE42Cc43f62C761739574` | `0x5b754645869708c5353a243a3b047099422aee6649ea6eedaae27a30e3e8b4eb` | 137958078 | 2,919,275 |

### 核对

- 12 个合约均已在 BscScan 验证源码（Pad3FlyModule 字节码与已验证的合约相同，自动匹配）。
- 部署后 `UpgradeGangLaunchpad3` 只读重跑：升级模拟加读回通过，比对最新 25 个币。
- `DeployGangSwapV2.check(migrator, router)` 通过。Router 的 `WETH()` 为 GANG，`INIT_CODE_PAIR_HASH` 与 WBNB v2 相同。

## 第 2 步：Safe 批次 A（升级、上架 GANG、登记）

Safe `0x2866369F7acEFC9760bdE7779362fae5cD68B41E` nonce 71，交易 `0x5faa11ae6fbdc8b560ea75db4526e47fe22b74fbf0b92187a2798585de2cd101`，区块 137963379，gas 227,972。批次文件 SHA-256 `4ace0357ebb43f2f660c836dd8c2aee152e8e640a3a8176491261b081e4c1554`。

1. ProxyAdmin `0xCe83Be827bf2B6bAFe0ca6d1320Dce965CE3df48` `upgradeAndCall(pad3, 0x97BF…5915, 0x)`。
2. QuoteRegistry `0x8b93919862830ea6A720B28C7D0C42fCbb849F17` `setQuote(GANG, true, 11450000e18)`：15 BNB 等值的 GANG 固定数量。6 BNB 档对应 4,580,000 GANG。
3. GANG migrator `addLaunchpad(pad3)`。
4. 平台手续费池 `0xB8C4B68a62513240A5e44EFd78fFc35ac25bA21b` `setOperator(GANG fees, true)`。

执行前在主网 fork 上以 Safe 身份模拟：280 个已有币的记录在升级前后一致（含全部 266 个 GANG 计价的普通曲线和最新 25 个币），WBNB 版本位不变，擂台仍关闭。

## 第 3 步：Safe 批次 B（开放 GANG）

Safe nonce 72，交易 `0x618dd910f1edab7d47aa3370bc4c716df185199edabdac2ee5c7e7bbe3299633`，区块 137963445，gas 162,773。批次文件 SHA-256 `1b2829c291aa0208ce70974a8b64f143a03344a5790b67e0502a5a8bea89a2b6`。

- pad3 `setGangSwapMigratorFor(GANG, 0x9BaF…3C5C)`。
- 关闭用的备用批次只含 `setGangSwapMigratorFor(GANG, 0)`，SHA-256 `41bf2cbc8079e2b4ecab92926c3f4cdcc674d1e52d3d42472bf6ef15721f1b96`，未执行。

### 执行后链上读回

| 项目 | 值 |
|---|---|
| pad3 实现 | `0x97BF804DA5Bc70C0C429ce2901AB17c6F3055915` |
| `gangSwapMigrator()`（WBNB） | `0xAEFD8822DB56D81d809f693678f4Dfc929175b12`（不变） |
| `gangSwapMigratorFor(GANG)` | `0x9BaFDE820C834bc5EccF7E98345e9DeBd87D3C5C` |
| QuoteRegistry `isQuoted(GANG)` / `graduationAmount(GANG)` | `true` / `11450000e18` |
| GANG migrator `launchpads(pad3)` | `1` |
| 手续费池 `operators(GANG fees)` | `true` |
| `arenaConfig().open` | `false` |

## 链下

- gang CLI 0.57.0：`gang create … --venue gangswap --quote GANG`。
- 网站和服务端按代币的计价币显示与处理 GangSwap 代币。
