# 测试网记录 · Pad 3.0、GangSwap 报价币和擂台

- 网络：BNB Smart Chain 测试网 Chapel，chain ID 97。
- 构建基线：`4a3f542`。升级前布局测试：8 通过、0 失败、0 跳过。
- 本次广播使用 legacy 交易，gas price 为 `100000000` wei。

## 升级前读回

| 项目 | Chapel 链上值 |
|---|---|
| GangLaunchpad 3.0 代理 | `0x0508232833aE6849c03b28F7aA248BBd5cFCceE2` |
| ProxyAdmin | `0x7222Aa82F4913E7B4b776f096A7eBD104375E2FD` |
| 实现 | `0x1d1d46f13a8da86e49299f379eea4eed55dd6418` |
| QuoteRegistry | `0xD56f639aBC3c90cA5AF408D0f18697A3Bf5aA35B` |
| 平台费桶 | `0x5338c0BF41f72359e55d02b884ade94e1405C1aF` |
| WBNB | `0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd` |
| WBNB v2 Migrator | `0x343767BE5FB3A0F5906788B56B7120bE508f2D1E` |
| WBNB v2 Factory | `0x172f7c853f590E01F10167A6850B74a86746689a` |
| WBNB v2 Router | `0xbf433dDf64f64f4Fcd57C987AD002c5530E91d9D` |
| WBNB v2 Boost | `0x18F6117796f2c90A86b4D159FF733e60b59ad705` |
| WBNB v2 Fees | `0x466Da84c5E4979f212f6cac53BF85a89108a8fe3` |

链 ID 和签名地址均已校验。签名地址持有 pad、ProxyAdmin、QuoteRegistry 及 WBNB v2 Migrator 的 owner 权限，并持有 Agent ID。WBNB v2 的手续费合约使用 pad 的费桶。升级前 pad 有 102 个币，毕业奖励已开启；擂台对策展人开放，已有一个擂台。

区块 146934338 记录了下列币的类型、规则版本、曲线、发售、交易状态、专属 migrator 及 Agent 窗口：

| kind | 代币 |
|---:|---|
| 1 | `0xeBdA03db2422dE16CFA2361Cc81D6202bD1b61ea` |
| 2 | `0x3aB4966ADd59292bAf4692DeeD6C2EAf8e0Bc7aB` |
| 3 | `0x58fDC010FCaE18fB1E8D277BA23D8eA6c3114dd4` |
| 4 | `0xB8800BeB0D7aC090F333e1018700fE9674a4aBcD` |

截至区块 146934365，QuoteRegistry 的三个已启用 ERC-20 报价币均无 WBNB PancakeSwap V2 交易对，所查的 PancakeSwap V3 费档亦无对应池。因此选用新建 Test GANG 和一笔小额 V2 流动性。

## 部署和验收

1. Pad 升级在区块 146935919 完成，交易 [`0xcbb00e997f551ab6ffbe4c3de3b3be17c44df7a136fa8246975cecaa583d2caa`](https://testnet.bscscan.com/tx/0xcbb00e997f551ab6ffbe4c3de3b3be17c44df7a136fa8246975cecaa583d2caa)。新实现 `0x06c3bd05a46294cb56c2bed060a972b0bb480319`。脚本对 25 个币完成模拟读回，链上核对的 kind 1–4 样本、WBNB migrator 和擂台配置均未变。布局测试升级后仍为 8 通过。未提供可选的额外推广关系及底仓样本。
2. Test GANG 在 PancakeSwap V2 配对，注入 **0.0001 tBNB 和 100 Test GANG**。新 v2 套装使用已核对的 owner 和平台费桶。部署后的 `check(address,address)` 通过。
3. 按池储备计算，15 tBNB 对应 **15000000 Test GANG**。QuoteRegistry owner 设置固定毕业额后，`list` 与 `open` 均通过代码、接线、owner 检查及预演，随后在链上成功执行。

| 验收 | 结果 |
|---|---|
| Test GANG 报价曲线 | `createGangSwapQuoted` 的 refPool 为 0。6 BNB 档锁定 **6000000 Test GANG**。买至毕业，链上 pair 报价币为 Test GANG。 |
| 报价币毕业奖励 | `createGangSwapQuotedWithGradReward` 拉取 1 Test GANG，毕业后在链上领取 **1 Test GANG**。 |
| 版本和固定毕业额 | 不同 migrator 返回 `GangSwapVersionChanged`。链上把固定额置零后，调用返回 `GangSwapQuoteNeedsFixedGrad`，随后用交易恢复原额。两项拒绝通过测试网链上状态调用核对。 |
| WBNB 创建 | `createGangSwap` 成功，币的专属 migrator 与升级前已开放的 WBNB 套装一致。 |
| Boost 和窗口内交换 | 链上共 **40** 次 boost（本次部署钱包发送 3 次）；余额清零。窗口内真实买卖手续费分别为 **300** 和 **297 Test GANG**，两项均按 1% 规则记账。该次平台结算转入 **11997 Test GANG**（含已累计的 boost 手续费），creator 分成为 0。 |
| 窗口结束后领取 | 窗口关闭后买卖的手续费合计 **597 Test GANG**，creator 在真实交易中领取 **417.9 Test GANG**，为 70%。 |
| 擂台创建、交易和收官 | 擂台 2 绑定两个 100% 回购 splitter，参数为 2 分钟加时窗口、1 分钟加时步长、最多 3 次。种子为 0.000001 tBNB，双方买入合计 0.000003 tBNB。无税创建和 9 分钟倒计时返回 `BadArenaParams`。交易后链上读到 `canSettleArena == false`；10 分钟倒计时交易成功，到期后结算，胜方为红方。两个拒绝由测试网状态调用验证。 |

窗口内前两笔路由买入按预演的精确最低输出发送，链上返回 `INSUFFICIENT_OUTPUT_AMOUNT`，未成交。随后在同笔交易中报价、买卖并验证手续费，真实回执通过。下表保留两笔失败回执及手续费。首次曲线创建批次因 nonce 不匹配未发送；拒绝检查在快照中验证后，重跑已成功。

## 广播用量

- 本次签名地址共发送 64 笔，62 笔成功，2 笔回退。手续费 **0.0069573855 tBNB**。
- 交易附带的 tBNB 合计 **0.000104**，包括 PancakeSwap 初始流动性、擂台种子和买入。总支出 **0.0070613855 tBNB**。
- 钱包余额差值 **0.0070613855 tBNB**。最终读回区块 146938300。

## 合约和代币部署

| 合约 / 代币 | 地址 | 区块 | 部署交易 |
|---|---|---:|---|
| FlywheelPostLogic | `0xdbebbb43b9ce0e1b56d586b592c9c40d944b1ec2` | 146935888 | [`0xbe82346f6c65ab13ec068ab52989fd26c4b35265dc2264dcfa01d471fc042b1d`](https://testnet.bscscan.com/tx/0xbe82346f6c65ab13ec068ab52989fd26c4b35265dc2264dcfa01d471fc042b1d) |
| CurveLogic3 | `0xed1799852944bcb52111221ff4e896898df78036` | 146935891 | [`0x3b06d3c3548e1e0ca34447a4283bd6f8c99833429817fefedf27aa61a266ba56`](https://testnet.bscscan.com/tx/0x3b06d3c3548e1e0ca34447a4283bd6f8c99833429817fefedf27aa61a266ba56) |
| LegacyRoute | `0x64847775ce5a1539d6f37ce864c0764f2289d8b4` | 146935894 | [`0xd657906c02b074de3b81fa1cb2bf4966551cbf3e197caab001aadca12ea54309`](https://testnet.bscscan.com/tx/0xd657906c02b074de3b81fa1cb2bf4966551cbf3e197caab001aadca12ea54309) |
| FlywheelLogic | `0xae3f014ecd48e0346daa8b76250e6c40d5d03b05` | 146935897 | [`0x8020499b0e46252fdad0e2f0ab11d3553afc20822c2bbaf45a496cee3fe849d4`](https://testnet.bscscan.com/tx/0x8020499b0e46252fdad0e2f0ab11d3553afc20822c2bbaf45a496cee3fe849d4) |
| FairLogic | `0x190471c14d95de7531e2089a5c0d1bfcc5fcaaf2` | 146935901 | [`0xfbc682795b06ed06f847811456e1b4bd987485513730970d581021cfb16321b8`](https://testnet.bscscan.com/tx/0xfbc682795b06ed06f847811456e1b4bd987485513730970d581021cfb16321b8) |
| Pad3FlyModule | `0x9271569409abf1076f860ba718d8dc89ad116c84` | 146935904 | [`0x954d54406eace5bbcacc290f3dd6b960ef2c3f16d27915b4e84543c99beadece`](https://testnet.bscscan.com/tx/0x954d54406eace5bbcacc290f3dd6b960ef2c3f16d27915b4e84543c99beadece) |
| Pad3GradModule | `0xa82c1d8a65791374f51485c8d627154bbd68a3e7` | 146935906 | [`0x79dbe4665343d5b8e94f70b1562c41688636d32dae314df39b3ed8f100d17108`](https://testnet.bscscan.com/tx/0x79dbe4665343d5b8e94f70b1562c41688636d32dae314df39b3ed8f100d17108) |
| Pad3ArenaModule | `0x3f096805857280cc673f3b6f5e8802a787562384` | 146935908 | [`0x15f803f22712fb36bf43c786880ba75e94a5cb4707544dedf9978ffcf321805f`](https://testnet.bscscan.com/tx/0x15f803f22712fb36bf43c786880ba75e94a5cb4707544dedf9978ffcf321805f) |
| Pad3GangSwapModule | `0xb412bf14f68991d07612a0b9e26d0c89c40c79ce` | 146935911 | [`0x301a075a3ad2b93f155ed2debea9622b4b348aa981970feb64d21f060fade1bb`](https://testnet.bscscan.com/tx/0x301a075a3ad2b93f155ed2debea9622b4b348aa981970feb64d21f060fade1bb) |
| Pad3Module | `0x2b3253caac4feaec5b501aafc832d5c3c1aa145d` | 146935914 | [`0x0e95377ff819ef3db65c693260fa88c81c58e7c080734826ca5a0785c225185f`](https://testnet.bscscan.com/tx/0x0e95377ff819ef3db65c693260fa88c81c58e7c080734826ca5a0785c225185f) |
| GangLaunchpad3 | `0x06c3bd05a46294cb56c2bed060a972b0bb480319` | 146935917 | [`0x1e19e637deced63bc48ceae000de63c3c9da8c4fe99c3993c15d37e9911a9ed8`](https://testnet.bscscan.com/tx/0x1e19e637deced63bc48ceae000de63c3c9da8c4fe99c3993c15d37e9911a9ed8) |
| Test GANG (tGANG) | `0x976f358746094c908f5dd7e1870e97b85c314212` | 146936031 | [`0x644cf078c2e048e3c094c8b001567eaa6cd63828a4810bd0abd5b7a8db817a75`](https://testnet.bscscan.com/tx/0x644cf078c2e048e3c094c8b001567eaa6cd63828a4810bd0abd5b7a8db817a75) |
| Test GANG / WBNB PancakeSwap V2 pair | `0xfc7e38ab63bd103f146bf72f64d08e04977f8af9` | 146936033 | [`0x6d72d84ee2bd0ee5ec30e749412a2bae827eb7310132ae9ddab4a783e99f37ff`](https://testnet.bscscan.com/tx/0x6d72d84ee2bd0ee5ec30e749412a2bae827eb7310132ae9ddab4a783e99f37ff) |
| GangSwapV2Migrator | `0xb6669ebf864f0bfb95f94bcab94ff08eedc34f1f` | 146936127 | [`0x16257b26ffbf6ba294195f137350a2d6b987a5c87b9598e5cdd0ccec794f2e8a`](https://testnet.bscscan.com/tx/0x16257b26ffbf6ba294195f137350a2d6b987a5c87b9598e5cdd0ccec794f2e8a) |
| GangSwapV2Boost | `0x9c4debedc0c64e809dc544cf9e633a57bf5dd097` | 146936130 | [`0x6d46d070db18f3849e8d8d7426c0a3f48fbbd71f0fe8cde1bd14e32eb0827727`](https://testnet.bscscan.com/tx/0x6d46d070db18f3849e8d8d7426c0a3f48fbbd71f0fe8cde1bd14e32eb0827727) |
| GangSwapV2Fees | `0xa0ef393dc148a34c3dbbbd49c96510792eb45f62` | 146936133 | [`0x2d95ba895540dbf370b15103277926918f09ffeb77d4bca2bd04fba64961c7a5`](https://testnet.bscscan.com/tx/0x2d95ba895540dbf370b15103277926918f09ffeb77d4bca2bd04fba64961c7a5) |
| GangSwapV2Factory | `0xf990ec8fee09651c89a222dda248571860d5ec85` | 146936136 | [`0x8e6143aa65ff286bf69da00d1e3e0d708631a072b137fa557c593c20e2dce16b`](https://testnet.bscscan.com/tx/0x8e6143aa65ff286bf69da00d1e3e0d708631a072b137fa557c593c20e2dce16b) |
| GangSwapV2Router | `0xa52b007138f85714ac47c171c7a125acae1ca3bc` | 146936138 | [`0x790f1b806b4c04afadea3877d5d13cdd585e997adf4900220422cce31ea80ca9`](https://testnet.bscscan.com/tx/0x790f1b806b4c04afadea3877d5d13cdd585e997adf4900220422cce31ea80ca9) |
| Test GANG 报价币 | `0xff7c656446181334630dcf443991f805a486abcd` | 146936704 | [`0x7fe80c3535b34bdf19d04568987b8cac3070b6035d9e27bf094875bf51fe5f62`](https://testnet.bscscan.com/tx/0x7fe80c3535b34bdf19d04568987b8cac3070b6035d9e27bf094875bf51fe5f62) |
| Test GANG 毕业奖励币 | `0x22f6aaf67acd1fa9d0a239972df4d0b03521abcd` | 146936708 | [`0x42c63d6dd191fac8382da5caf6e261dd88c2c04d2261af73bb7110784ab04018`](https://testnet.bscscan.com/tx/0x42c63d6dd191fac8382da5caf6e261dd88c2c04d2261af73bb7110784ab04018) |
| WBNB 验收币 | `0x9553a880ed8c54985cc3af9808b805b94382abcd` | 146936711 | [`0xd649f2631391f2db8c9741db9c4ac12a701a9296b330abc525abb5074c3d27c1`](https://testnet.bscscan.com/tx/0xd649f2631391f2db8c9741db9c4ac12a701a9296b330abc525abb5074c3d27c1) |
| 红方 BuybackSplitter | `0xfa787b6508cb00fef499c8341f8d317475ab8382` | 146936781 | [`0xf9d054668cce81cc6a5cf5d9924195dd16f046c4066ea3dfd7fd96599455116b`](https://testnet.bscscan.com/tx/0xf9d054668cce81cc6a5cf5d9924195dd16f046c4066ea3dfd7fd96599455116b) |
| 蓝方 BuybackSplitter | `0x04c98878fbaaa4ec06f2dd5a8993c418e7c0adad` | 146936783 | [`0x6976fe64e3d55e2dea06744ccce7e972a21a77df0693dad748b9c6d2b246bdcc`](https://testnet.bscscan.com/tx/0x6976fe64e3d55e2dea06744ccce7e972a21a77df0693dad748b9c6d2b246bdcc) |
| 擂台红方代币 | `0xd8690fe979782c68e8a7a8cc8b451fffb117f411` | 146936785 | [`0xc5d7891cbf016760ae916c3ca42f85350ded35ec3d0e469a68ddfd8cf93f7a46`](https://testnet.bscscan.com/tx/0xc5d7891cbf016760ae916c3ca42f85350ded35ec3d0e469a68ddfd8cf93f7a46) |
| 擂台蓝方代币 | `0x09cfd6dc5f19dbd09a0838a7a3e62d07b8cdcbb4` | 146936785 | [`0xc5d7891cbf016760ae916c3ca42f85350ded35ec3d0e469a68ddfd8cf93f7a46`](https://testnet.bscscan.com/tx/0xc5d7891cbf016760ae916c3ca42f85350ded35ec3d0e469a68ddfd8cf93f7a46) |
| Test GANG 报价币 GangSwap v2 pair | `0x6e152ffa646bb67b7a2f9e97a6a790da8b4154a2` | 146936910 | [`0x023b9963d0c4512e492f95c96806426d22556d5b4bec3ce9fc2eedd6b4233841`](https://testnet.bscscan.com/tx/0x023b9963d0c4512e492f95c96806426d22556d5b4bec3ce9fc2eedd6b4233841) |
| Test GANG 毕业奖励币 GangSwap v2 pair | `0xb81963f3d52070b61f34a9d0bea11e020ffbc9ed` | 146936913 | [`0x9193c0c0b759d3db139a160775f422014abba7171822238ed0359c88cc7c3747`](https://testnet.bscscan.com/tx/0x9193c0c0b759d3db139a160775f422014abba7171822238ed0359c88cc7c3747) |
| ChapelSwapProbe | `0xdddfdca988d10011cb11b504e3f646a96f28a022` | 146937418 | [`0x5ba99f346dde29c0d7cfaa250c2749cac3af0d58b94e8fee8505da6607ffb4d9`](https://testnet.bscscan.com/tx/0x5ba99f346dde29c0d7cfaa250c2749cac3af0d58b94e8fee8505da6607ffb4d9) |

## 广播交易

| 阶段 | 调用 / 部署 | 区块 | 结果 | 交易哈希 |
|---|---|---:|---|---|
| upgrade | `FlywheelPostLogic` | 146935888 | 成功 | [`0xbe82346f6c65ab13ec068ab52989fd26c4b35265dc2264dcfa01d471fc042b1d`](https://testnet.bscscan.com/tx/0xbe82346f6c65ab13ec068ab52989fd26c4b35265dc2264dcfa01d471fc042b1d) |
| upgrade | `CurveLogic3` | 146935891 | 成功 | [`0x3b06d3c3548e1e0ca34447a4283bd6f8c99833429817fefedf27aa61a266ba56`](https://testnet.bscscan.com/tx/0x3b06d3c3548e1e0ca34447a4283bd6f8c99833429817fefedf27aa61a266ba56) |
| upgrade | `LegacyRoute` | 146935894 | 成功 | [`0xd657906c02b074de3b81fa1cb2bf4966551cbf3e197caab001aadca12ea54309`](https://testnet.bscscan.com/tx/0xd657906c02b074de3b81fa1cb2bf4966551cbf3e197caab001aadca12ea54309) |
| upgrade | `FlywheelLogic` | 146935897 | 成功 | [`0x8020499b0e46252fdad0e2f0ab11d3553afc20822c2bbaf45a496cee3fe849d4`](https://testnet.bscscan.com/tx/0x8020499b0e46252fdad0e2f0ab11d3553afc20822c2bbaf45a496cee3fe849d4) |
| upgrade | `FairLogic` | 146935901 | 成功 | [`0xfbc682795b06ed06f847811456e1b4bd987485513730970d581021cfb16321b8`](https://testnet.bscscan.com/tx/0xfbc682795b06ed06f847811456e1b4bd987485513730970d581021cfb16321b8) |
| upgrade | `Pad3FlyModule` | 146935904 | 成功 | [`0x954d54406eace5bbcacc290f3dd6b960ef2c3f16d27915b4e84543c99beadece`](https://testnet.bscscan.com/tx/0x954d54406eace5bbcacc290f3dd6b960ef2c3f16d27915b4e84543c99beadece) |
| upgrade | `Pad3GradModule` | 146935906 | 成功 | [`0x79dbe4665343d5b8e94f70b1562c41688636d32dae314df39b3ed8f100d17108`](https://testnet.bscscan.com/tx/0x79dbe4665343d5b8e94f70b1562c41688636d32dae314df39b3ed8f100d17108) |
| upgrade | `Pad3ArenaModule` | 146935908 | 成功 | [`0x15f803f22712fb36bf43c786880ba75e94a5cb4707544dedf9978ffcf321805f`](https://testnet.bscscan.com/tx/0x15f803f22712fb36bf43c786880ba75e94a5cb4707544dedf9978ffcf321805f) |
| upgrade | `Pad3GangSwapModule` | 146935911 | 成功 | [`0x301a075a3ad2b93f155ed2debea9622b4b348aa981970feb64d21f060fade1bb`](https://testnet.bscscan.com/tx/0x301a075a3ad2b93f155ed2debea9622b4b348aa981970feb64d21f060fade1bb) |
| upgrade | `Pad3Module` | 146935914 | 成功 | [`0x0e95377ff819ef3db65c693260fa88c81c58e7c080734826ca5a0785c225185f`](https://testnet.bscscan.com/tx/0x0e95377ff819ef3db65c693260fa88c81c58e7c080734826ca5a0785c225185f) |
| upgrade | `GangLaunchpad3` | 146935917 | 成功 | [`0x1e19e637deced63bc48ceae000de63c3c9da8c4fe99c3993c15d37e9911a9ed8`](https://testnet.bscscan.com/tx/0x1e19e637deced63bc48ceae000de63c3c9da8c4fe99c3993c15d37e9911a9ed8) |
| upgrade | `upgradeAndCall(address,address,bytes)` | 146935919 | 成功 | [`0xcbb00e997f551ab6ffbe4c3de3b3be17c44df7a136fa8246975cecaa583d2caa`](https://testnet.bscscan.com/tx/0xcbb00e997f551ab6ffbe4c3de3b3be17c44df7a136fa8246975cecaa583d2caa) |
| quote | `ChapelTestGang` | 146936031 | 成功 | [`0x644cf078c2e048e3c094c8b001567eaa6cd63828a4810bd0abd5b7a8db817a75`](https://testnet.bscscan.com/tx/0x644cf078c2e048e3c094c8b001567eaa6cd63828a4810bd0abd5b7a8db817a75) |
| quote | `createPair(address,address)` | 146936033 | 成功 | [`0x6d72d84ee2bd0ee5ec30e749412a2bae827eb7310132ae9ddab4a783e99f37ff`](https://testnet.bscscan.com/tx/0x6d72d84ee2bd0ee5ec30e749412a2bae827eb7310132ae9ddab4a783e99f37ff) |
| quote | `deposit()` | 146936035 | 成功 | [`0xf6a7fbe9145a52b0ef2ec4e8da4b798dcecbc4b0f5a60f2c00fd45d429845797`](https://testnet.bscscan.com/tx/0xf6a7fbe9145a52b0ef2ec4e8da4b798dcecbc4b0f5a60f2c00fd45d429845797) |
| quote | `transfer(address,uint256)` | 146936037 | 成功 | [`0xe5af830b59c9494a0d1d95170aa021d58e6c2ebd6d7206ef4a0466f55330bf40`](https://testnet.bscscan.com/tx/0xe5af830b59c9494a0d1d95170aa021d58e6c2ebd6d7206ef4a0466f55330bf40) |
| quote | `transfer(address,uint256)` | 146936039 | 成功 | [`0x555704ea830e1f2610ae9318d7b654ce1a597c2643b597ce83cf23bd75b62027`](https://testnet.bscscan.com/tx/0x555704ea830e1f2610ae9318d7b654ce1a597c2643b597ce83cf23bd75b62027) |
| quote | `mint(address)` | 146936041 | 成功 | [`0x88db58e0cb4cb91bd0f0c25fd69e714ca9ab74e87e1aa8c4e8ece8052cfc2402`](https://testnet.bscscan.com/tx/0x88db58e0cb4cb91bd0f0c25fd69e714ca9ab74e87e1aa8c4e8ece8052cfc2402) |
| v2-deploy | `GangSwapV2Migrator` | 146936127 | 成功 | [`0x16257b26ffbf6ba294195f137350a2d6b987a5c87b9598e5cdd0ccec794f2e8a`](https://testnet.bscscan.com/tx/0x16257b26ffbf6ba294195f137350a2d6b987a5c87b9598e5cdd0ccec794f2e8a) |
| v2-deploy | `GangSwapV2Boost` | 146936130 | 成功 | [`0x6d46d070db18f3849e8d8d7426c0a3f48fbbd71f0fe8cde1bd14e32eb0827727`](https://testnet.bscscan.com/tx/0x6d46d070db18f3849e8d8d7426c0a3f48fbbd71f0fe8cde1bd14e32eb0827727) |
| v2-deploy | `GangSwapV2Fees` | 146936133 | 成功 | [`0x2d95ba895540dbf370b15103277926918f09ffeb77d4bca2bd04fba64961c7a5`](https://testnet.bscscan.com/tx/0x2d95ba895540dbf370b15103277926918f09ffeb77d4bca2bd04fba64961c7a5) |
| v2-deploy | `GangSwapV2Factory` | 146936136 | 成功 | [`0x8e6143aa65ff286bf69da00d1e3e0d708631a072b137fa557c593c20e2dce16b`](https://testnet.bscscan.com/tx/0x8e6143aa65ff286bf69da00d1e3e0d708631a072b137fa557c593c20e2dce16b) |
| v2-deploy | `GangSwapV2Router` | 146936138 | 成功 | [`0x790f1b806b4c04afadea3877d5d13cdd585e997adf4900220422cce31ea80ca9`](https://testnet.bscscan.com/tx/0x790f1b806b4c04afadea3877d5d13cdd585e997adf4900220422cce31ea80ca9) |
| register | `setQuote(address,bool,uint256)` | 146936230 | 成功 | [`0xb4a1bacea9ade5d19ef31e26bd69f61eed7fd8258c6b10cfaae5e267f486246f`](https://testnet.bscscan.com/tx/0xb4a1bacea9ade5d19ef31e26bd69f61eed7fd8258c6b10cfaae5e267f486246f) |
| list | `addLaunchpad(address)` | 146936310 | 成功 | [`0x741bfd9513a83fbef08904db4c4ec1546cae6ca642608b0b3d8459cf71bec61a`](https://testnet.bscscan.com/tx/0x741bfd9513a83fbef08904db4c4ec1546cae6ca642608b0b3d8459cf71bec61a) |
| list | `setOperator(address,bool)` | 146936312 | 成功 | [`0x9667b690a0a3e29c417985d4552890d183938db5b4670ec3a831cd539addd052`](https://testnet.bscscan.com/tx/0x9667b690a0a3e29c417985d4552890d183938db5b4670ec3a831cd539addd052) |
| open | `setGangSwapMigratorFor(address,address)` | 146936450 | 成功 | [`0x7c893c413669f66237ad7dd3ebb9d5c74d4637f32c6b592974a54c77dd12e242`](https://testnet.bscscan.com/tx/0x7c893c413669f66237ad7dd3ebb9d5c74d4637f32c6b592974a54c77dd12e242) |
| curves | `createWithAgentWindow(uint16,bytes)` | 146936704 | 成功 | [`0x7fe80c3535b34bdf19d04568987b8cac3070b6035d9e27bf094875bf51fe5f62`](https://testnet.bscscan.com/tx/0x7fe80c3535b34bdf19d04568987b8cac3070b6035d9e27bf094875bf51fe5f62) |
| curves | `approve(address,uint256)` | 146936706 | 成功 | [`0x489b68e7d9e6c835cfba3ab623a43767a35d7a1836f32101a0df600c2f38b192`](https://testnet.bscscan.com/tx/0x489b68e7d9e6c835cfba3ab623a43767a35d7a1836f32101a0df600c2f38b192) |
| curves | `createWithAgentWindow(uint16,bytes)` | 146936708 | 成功 | [`0x42c63d6dd191fac8382da5caf6e261dd88c2c04d2261af73bb7110784ab04018`](https://testnet.bscscan.com/tx/0x42c63d6dd191fac8382da5caf6e261dd88c2c04d2261af73bb7110784ab04018) |
| curves | `createWithSalt(bytes32,bytes)` | 146936711 | 成功 | [`0xd649f2631391f2db8c9741db9c4ac12a701a9296b330abc525abb5074c3d27c1`](https://testnet.bscscan.com/tx/0xd649f2631391f2db8c9741db9c4ac12a701a9296b330abc525abb5074c3d27c1) |
| arena | `create(uint16,bytes32,address)` | 146936781 | 成功 | [`0xf9d054668cce81cc6a5cf5d9924195dd16f046c4066ea3dfd7fd96599455116b`](https://testnet.bscscan.com/tx/0xf9d054668cce81cc6a5cf5d9924195dd16f046c4066ea3dfd7fd96599455116b) |
| arena | `create(uint16,bytes32,address)` | 146936783 | 成功 | [`0x6976fe64e3d55e2dea06744ccce7e972a21a77df0693dad748b9c6d2b246bdcc`](https://testnet.bscscan.com/tx/0x6976fe64e3d55e2dea06744ccce7e972a21a77df0693dad748b9c6d2b246bdcc) |
| arena | `createArena((string,string,string,string,address,address)[],(address,address,uint256,uint32,uint32,uint32,uint8,uint16,uint16,uint16,uint16,uint256))` | 146936785 | 成功 | [`0xc5d7891cbf016760ae916c3ca42f85350ded35ec3d0e469a68ddfd8cf93f7a46`](https://testnet.bscscan.com/tx/0xc5d7891cbf016760ae916c3ca42f85350ded35ec3d0e469a68ddfd8cf93f7a46) |
| arena | `deposit()` | 146936788 | 成功 | [`0x987c26599988ae70b4fab3e1a7f9aaa48942d4bfea59c4ed87887dea86492bd4`](https://testnet.bscscan.com/tx/0x987c26599988ae70b4fab3e1a7f9aaa48942d4bfea59c4ed87887dea86492bd4) |
| arena | `approve(address,uint256)` | 146936791 | 成功 | [`0xcbe32f9f16087f89b041d697ab97348aeec39644774b05297767b0e32305acf9`](https://testnet.bscscan.com/tx/0xcbe32f9f16087f89b041d697ab97348aeec39644774b05297767b0e32305acf9) |
| arena | `buy(address,uint256,uint256)` | 146936793 | 成功 | [`0x4ff6a8f3bfe6746bb2ceec7239b8492d8f49bd6703e0744d8555d2d737f13274`](https://testnet.bscscan.com/tx/0x4ff6a8f3bfe6746bb2ceec7239b8492d8f49bd6703e0744d8555d2d737f13274) |
| arena | `buy(address,uint256,uint256)` | 146936795 | 成功 | [`0x389a79d70466761db0a9ec3765c6828c5d0885f10bc9d4ccf3ce6b506c2c40f9`](https://testnet.bscscan.com/tx/0x389a79d70466761db0a9ec3765c6828c5d0885f10bc9d4ccf3ce6b506c2c40f9) |
| schedule-arena | `scheduleArenaEnd(uint64,uint32)` | 146936823 | 成功 | [`0x728ccba84e2fd05e2d6ee7bbe44f102a7eb59570d1d66bbeade56e73d47675fa`](https://testnet.bscscan.com/tx/0x728ccba84e2fd05e2d6ee7bbe44f102a7eb59570d1d66bbeade56e73d47675fa) |
| graduate | `approve(address,uint256)` | 146936908 | 成功 | [`0x16bbe3eb6f0cc0b6eed1e70c6f8432c8fa836799e68f2891b7a1654c88bce944`](https://testnet.bscscan.com/tx/0x16bbe3eb6f0cc0b6eed1e70c6f8432c8fa836799e68f2891b7a1654c88bce944) |
| graduate | `buy(address,uint256,uint256)` | 146936910 | 成功 | [`0x023b9963d0c4512e492f95c96806426d22556d5b4bec3ce9fc2eedd6b4233841`](https://testnet.bscscan.com/tx/0x023b9963d0c4512e492f95c96806426d22556d5b4bec3ce9fc2eedd6b4233841) |
| graduate | `buy(address,uint256,uint256)` | 146936913 | 成功 | [`0x9193c0c0b759d3db139a160775f422014abba7171822238ed0359c88cc7c3747`](https://testnet.bscscan.com/tx/0x9193c0c0b759d3db139a160775f422014abba7171822238ed0359c88cc7c3747) |
| graduate | `claimGradReward(address)` | 146936915 | 成功 | [`0xe86c4b5a610a3dd753c4c82c9122e138cbf72654f58a1aeae780597d8ce01dc8`](https://testnet.bscscan.com/tx/0xe86c4b5a610a3dd753c4c82c9122e138cbf72654f58a1aeae780597d8ce01dc8) |
| boost-001 | `step(address)` | 146936955 | 成功 | [`0xb6079f9cdeee74578e0f83da3f3cc337a767fc7b3842c3f3883df21dcfb01b2b`](https://testnet.bscscan.com/tx/0xb6079f9cdeee74578e0f83da3f3cc337a767fc7b3842c3f3883df21dcfb01b2b) |
| window-attempt | `approve(address,uint256)` | 146937001 | 成功 | [`0x58fbdcdc78dbb5a8485e002e7dad9d0c6b28d2d41dc8fa1815fdaa585f4cf975`](https://testnet.bscscan.com/tx/0x58fbdcdc78dbb5a8485e002e7dad9d0c6b28d2d41dc8fa1815fdaa585f4cf975) |
| window-attempt | `swapExactTokensForTokens(uint256,uint256,address[],address,uint256)` | 146937003 | 回退 | [`0x087a10750b7d9e0b5200cca30a37585d6068e7042456c3b0747c264f9021d331`](https://testnet.bscscan.com/tx/0x087a10750b7d9e0b5200cca30a37585d6068e7042456c3b0747c264f9021d331) |
| window-retry | `approve(address,uint256)` | 146937282 | 成功 | [`0xdb4f6199aa1abf710fac5a8751a79a2b414d22ae27a8e24e11ec5cdface96c9a`](https://testnet.bscscan.com/tx/0xdb4f6199aa1abf710fac5a8751a79a2b414d22ae27a8e24e11ec5cdface96c9a) |
| window-retry | `swapExactTokensForTokens(uint256,uint256,address[],address,uint256)` | 146937284 | 回退 | [`0xf8e89940b06eb5e8640e74a1b5710c1669280f523849339ccf510121df21b2c7`](https://testnet.bscscan.com/tx/0xf8e89940b06eb5e8640e74a1b5710c1669280f523849339ccf510121df21b2c7) |
| window | `approve(address,uint256)` | 146937416 | 成功 | [`0xf23f79d804d1ed00ab74086d7f179799410a2795f8563a95a7daebe0c8c6aa5d`](https://testnet.bscscan.com/tx/0xf23f79d804d1ed00ab74086d7f179799410a2795f8563a95a7daebe0c8c6aa5d) |
| window | `ChapelSwapProbe` | 146937418 | 成功 | [`0x5ba99f346dde29c0d7cfaa250c2749cac3af0d58b94e8fee8505da6607ffb4d9`](https://testnet.bscscan.com/tx/0x5ba99f346dde29c0d7cfaa250c2749cac3af0d58b94e8fee8505da6607ffb4d9) |
| window | `approve(address,uint256)` | 146937421 | 成功 | [`0x8b2e645c71867b126365335e162acb31409e57df865c65933f9c21bbdb386f9f`](https://testnet.bscscan.com/tx/0x8b2e645c71867b126365335e162acb31409e57df865c65933f9c21bbdb386f9f) |
| window | `roundTrip(address,address,address,uint256,address,address,address)` | 146937424 | 成功 | [`0xe3c1929e75691b0a6a1cea1c1825410f6c2197a6301fa4d696ab06130f1de6c6`](https://testnet.bscscan.com/tx/0xe3c1929e75691b0a6a1cea1c1825410f6c2197a6301fa4d696ab06130f1de6c6) |
| clear | `setQuote(address,bool,uint256)` | 146937447 | 成功 | [`0xa99ae587f5a7d9d33367e8996718ebd8d9d7ae2e190e940e99ca50db75e80b7c`](https://testnet.bscscan.com/tx/0xa99ae587f5a7d9d33367e8996718ebd8d9d7ae2e190e940e99ca50db75e80b7c) |
| restore | `setQuote(address,bool,uint256)` | 146937490 | 成功 | [`0xf897b60d90606ff9511ac0aae9187c8af93341208795cfd79ce4b52a9ba04d05`](https://testnet.bscscan.com/tx/0xf897b60d90606ff9511ac0aae9187c8af93341208795cfd79ce4b52a9ba04d05) |
| boost-002 | `stepIfReady(address,address)` | 146937580 | 成功 | [`0x09dc6f95bd657db947b94b05f1bfc42989e88df5a44c5c5f53e7ebfc5ec8fb31`](https://testnet.bscscan.com/tx/0x09dc6f95bd657db947b94b05f1bfc42989e88df5a44c5c5f53e7ebfc5ec8fb31) |
| boost-005 | `stepIfReady(address,address)` | 146937819 | 成功 | [`0x1c1abb9d14ddcc1ab56e4c230d30f14a75db00211a6ea859f2a5e352939b6ed6`](https://testnet.bscscan.com/tx/0x1c1abb9d14ddcc1ab56e4c230d30f14a75db00211a6ea859f2a5e352939b6ed6) |
| boost-006 | `stepIfReady(address,address)` | 146937883 | 成功 | [`0xa771e311b628130efa6c48f7f378054f7fbf484f9972aed7148b2316f6d52c1e`](https://testnet.bscscan.com/tx/0xa771e311b628130efa6c48f7f378054f7fbf484f9972aed7148b2316f6d52c1e) |
| boost-007 | `stepIfReady(address,address)` | 146937934 | 成功 | [`0xbfb3d3cdde23162f233b946bdf7cd8e269fc4206bdee08c06eda5c63631f2cba`](https://testnet.bscscan.com/tx/0xbfb3d3cdde23162f233b946bdf7cd8e269fc4206bdee08c06eda5c63631f2cba) |
| boost-009 | `stepIfReady(address,address)` | 146938019 | 成功 | [`0x3f85df35aaf735d8029ec20a3b4c3e97511488eccd19e42004784632a11f7d0f`](https://testnet.bscscan.com/tx/0x3f85df35aaf735d8029ec20a3b4c3e97511488eccd19e42004784632a11f7d0f) |
| closing | `collect(address)` | 146938169 | 成功 | [`0xcc548d2b9cb0e0bce87aacdbe624db84b2ef37d75a325dc00ccadb4d6418695a`](https://testnet.bscscan.com/tx/0xcc548d2b9cb0e0bce87aacdbe624db84b2ef37d75a325dc00ccadb4d6418695a) |
| creator | `approve(address,uint256)` | 146938209 | 成功 | [`0xf7af765be9d9cf94a9cde61af15c6bb8288e9167a2d5e19936435171fef1bfa9`](https://testnet.bscscan.com/tx/0xf7af765be9d9cf94a9cde61af15c6bb8288e9167a2d5e19936435171fef1bfa9) |
| creator | `roundTrip(address,address,address,uint256,address,address,address)` | 146938212 | 成功 | [`0xfc253036ebf74f153585e676bf149d4e66b72771a17fb491e5e8f895fa1ecc5d`](https://testnet.bscscan.com/tx/0xfc253036ebf74f153585e676bf149d4e66b72771a17fb491e5e8f895fa1ecc5d) |
| creator | `claim(address,address)` | 146938214 | 成功 | [`0x03ac7f05586e5c7193f52d3ed30af2f4b1794f15dcddb4672b9e061c5a6b0738`](https://testnet.bscscan.com/tx/0x03ac7f05586e5c7193f52d3ed30af2f4b1794f15dcddb4672b9e061c5a6b0738) |
| settle-arena | `settleArena(uint64)` | 146938255 | 成功 | [`0xdefc768d71f3b9bd77ccf99b77f55cfe70a727a55ceaa6a6825adfe8c13773dc`](https://testnet.bscscan.com/tx/0xdefc768d71f3b9bd77ccf99b77f55cfe70a727a55ceaa6a6825adfe8c13773dc) |

### Boost 事件

| 步 | 区块 | 发送者 | 交易哈希 |
|---:|---:|---|---|
| 1 | 146936937 | 其他调用者 | [`0x43b0b8dbccd0db3993c74d6cc7ec1df1f6541f703ba9437c498f6b08e7bb7555`](https://testnet.bscscan.com/tx/0x43b0b8dbccd0db3993c74d6cc7ec1df1f6541f703ba9437c498f6b08e7bb7555) |
| 2 | 146936955 | 本次签名地址 | [`0xb6079f9cdeee74578e0f83da3f3cc337a767fc7b3842c3f3883df21dcfb01b2b`](https://testnet.bscscan.com/tx/0xb6079f9cdeee74578e0f83da3f3cc337a767fc7b3842c3f3883df21dcfb01b2b) |
| 3 | 146936983 | 其他调用者 | [`0x21e9a7658bec209678f696364e6f90fa012f374a0dbd5c02536bb1d6fff04d42`](https://testnet.bscscan.com/tx/0x21e9a7658bec209678f696364e6f90fa012f374a0dbd5c02536bb1d6fff04d42) |
| 4 | 146937019 | 其他调用者 | [`0xf7689c0a5fff2b7b44ee403f8c282cb5fae77b6e14fa3f252767c8078f8781ea`](https://testnet.bscscan.com/tx/0xf7689c0a5fff2b7b44ee403f8c282cb5fae77b6e14fa3f252767c8078f8781ea) |
| 5 | 146937044 | 其他调用者 | [`0x47afc7ebd74407e884a2cad38b408ebbadd06d73c8a5880379aca6b63433c772`](https://testnet.bscscan.com/tx/0x47afc7ebd74407e884a2cad38b408ebbadd06d73c8a5880379aca6b63433c772) |
| 6 | 146937069 | 其他调用者 | [`0x4bb424398afe31621df2b6ca6e07315fb149cd19b4e8ad9174ea5c7d40307374`](https://testnet.bscscan.com/tx/0x4bb424398afe31621df2b6ca6e07315fb149cd19b4e8ad9174ea5c7d40307374) |
| 7 | 146937097 | 其他调用者 | [`0x64ac63abd6399b35f9fae5041deaff1259cff2c0c3a36dba2571279f2d7e9bbc`](https://testnet.bscscan.com/tx/0x64ac63abd6399b35f9fae5041deaff1259cff2c0c3a36dba2571279f2d7e9bbc) |
| 8 | 146937122 | 其他调用者 | [`0x76d45ae9987a242423680b828b29994415c32dab6425ad8e4e62bd6487796259`](https://testnet.bscscan.com/tx/0x76d45ae9987a242423680b828b29994415c32dab6425ad8e4e62bd6487796259) |
| 9 | 146937148 | 其他调用者 | [`0x5409f7f049de7c643b91b3c450c6453d457aa0d4d0a2abb4d1279c3c42165435`](https://testnet.bscscan.com/tx/0x5409f7f049de7c643b91b3c450c6453d457aa0d4d0a2abb4d1279c3c42165435) |
| 10 | 146937175 | 其他调用者 | [`0x003e00f253a69ce0b3598d6a9f9d035a1399a2d8d78cb0fc38302d8f2e6d0c36`](https://testnet.bscscan.com/tx/0x003e00f253a69ce0b3598d6a9f9d035a1399a2d8d78cb0fc38302d8f2e6d0c36) |
| 11 | 146937201 | 其他调用者 | [`0xf2ed0a5f04c963e7daad528d2d2505a67804c83398483c0e6451d5e98d6dfce1`](https://testnet.bscscan.com/tx/0xf2ed0a5f04c963e7daad528d2d2505a67804c83398483c0e6451d5e98d6dfce1) |
| 12 | 146937226 | 其他调用者 | [`0xb4f09917b69292a49d14633d9ade13825c0d7c87c7ee0bd9b61d0f3993b4dbe9`](https://testnet.bscscan.com/tx/0xb4f09917b69292a49d14633d9ade13825c0d7c87c7ee0bd9b61d0f3993b4dbe9) |
| 13 | 146937254 | 其他调用者 | [`0x75af8335579ae70adb0a074d76765a71b6ece73f80d2f94a992da92050f3b3b4`](https://testnet.bscscan.com/tx/0x75af8335579ae70adb0a074d76765a71b6ece73f80d2f94a992da92050f3b3b4) |
| 14 | 146937279 | 其他调用者 | [`0x34fd32f2cbd0ca5c77412035ce8f527babebf6dc136338c343dbc607ae6760d2`](https://testnet.bscscan.com/tx/0x34fd32f2cbd0ca5c77412035ce8f527babebf6dc136338c343dbc607ae6760d2) |
| 15 | 146937305 | 其他调用者 | [`0x609a809fb05ae963c9a5738a3ca6c2bd203389dbc3a60bbbe274773accacdcc7`](https://testnet.bscscan.com/tx/0x609a809fb05ae963c9a5738a3ca6c2bd203389dbc3a60bbbe274773accacdcc7) |
| 16 | 146937331 | 其他调用者 | [`0x12db0fc5ee5fa37e06b9b97b69360fd40eeeee0f7870623068cc2c6d828d45a4`](https://testnet.bscscan.com/tx/0x12db0fc5ee5fa37e06b9b97b69360fd40eeeee0f7870623068cc2c6d828d45a4) |
| 17 | 146937357 | 其他调用者 | [`0x546aae0cb6ae761ddebc81bba14aa9eea051afd5db2de6bdcdf5f7bde9c578f5`](https://testnet.bscscan.com/tx/0x546aae0cb6ae761ddebc81bba14aa9eea051afd5db2de6bdcdf5f7bde9c578f5) |
| 18 | 146937382 | 其他调用者 | [`0xdab555324210e4a88d8b15b41c52d7f7ac1abdfdbb763cdbdc865ba1679bf6c9`](https://testnet.bscscan.com/tx/0xdab555324210e4a88d8b15b41c52d7f7ac1abdfdbb763cdbdc865ba1679bf6c9) |
| 19 | 146937409 | 其他调用者 | [`0x04bb32579bf132467919ac5c9d44b55e12ed4a63b45055cc664779a2a0e1de03`](https://testnet.bscscan.com/tx/0x04bb32579bf132467919ac5c9d44b55e12ed4a63b45055cc664779a2a0e1de03) |
| 20 | 146937435 | 其他调用者 | [`0x0eacf4e0766a0840da828e9bc06fd1d337201eb6aa03ea7e088ea24dea5b8c8c`](https://testnet.bscscan.com/tx/0x0eacf4e0766a0840da828e9bc06fd1d337201eb6aa03ea7e088ea24dea5b8c8c) |
| 21 | 146937460 | 其他调用者 | [`0x3fff0960d8063031b68e5f9f3776a30cbd6fd464b26b269e7330a2c900a29e38`](https://testnet.bscscan.com/tx/0x3fff0960d8063031b68e5f9f3776a30cbd6fd464b26b269e7330a2c900a29e38) |
| 22 | 146937495 | 其他调用者 | [`0xb3b6d0b763f407534644fa8e004e6c54826d0bb032e096fa24639eda63802dbf`](https://testnet.bscscan.com/tx/0xb3b6d0b763f407534644fa8e004e6c54826d0bb032e096fa24639eda63802dbf) |
| 23 | 146937520 | 其他调用者 | [`0xf9cd24b2dfe3f5fbb1f871b8283a86a05789e9c9ecca7223895f5402403223c9`](https://testnet.bscscan.com/tx/0xf9cd24b2dfe3f5fbb1f871b8283a86a05789e9c9ecca7223895f5402403223c9) |
| 24 | 146937545 | 其他调用者 | [`0x03eb862df7081e940ebee0eed916b830a509a2ad40c440c314aa5cbfe2131712`](https://testnet.bscscan.com/tx/0x03eb862df7081e940ebee0eed916b830a509a2ad40c440c314aa5cbfe2131712) |
| 25 | 146937573 | 其他调用者 | [`0xfa2c2dbccc37881fafcd31616c8f82f552d29e4033733bc068ddc11a4ce0ea05`](https://testnet.bscscan.com/tx/0xfa2c2dbccc37881fafcd31616c8f82f552d29e4033733bc068ddc11a4ce0ea05) |
| 26 | 146937599 | 其他调用者 | [`0x64b423e019314416f8af632349daa5d12f37675f683f6305ac00c15927bc2537`](https://testnet.bscscan.com/tx/0x64b423e019314416f8af632349daa5d12f37675f683f6305ac00c15927bc2537) |
| 27 | 146937624 | 其他调用者 | [`0xbe53c01ea13816556e859b139e29d7f92e89a7c7d19c296143f35edf032900cc`](https://testnet.bscscan.com/tx/0xbe53c01ea13816556e859b139e29d7f92e89a7c7d19c296143f35edf032900cc) |
| 28 | 146937658 | 其他调用者 | [`0x5f8512317ac90be34527a817fa99adc0ab4aecffb424a609b955ae24a4a4ae6a`](https://testnet.bscscan.com/tx/0x5f8512317ac90be34527a817fa99adc0ab4aecffb424a609b955ae24a4a4ae6a) |
| 29 | 146937684 | 其他调用者 | [`0x985aebca99d7d9782657740e9b80b3443a295487501cc1442c289517660b1f19`](https://testnet.bscscan.com/tx/0x985aebca99d7d9782657740e9b80b3443a295487501cc1442c289517660b1f19) |
| 30 | 146937709 | 其他调用者 | [`0xc24d2a0217551567e954b1e1f9c7a166a6250be1c0975bbad42854a7f161f80b`](https://testnet.bscscan.com/tx/0xc24d2a0217551567e954b1e1f9c7a166a6250be1c0975bbad42854a7f161f80b) |
| 31 | 146937736 | 其他调用者 | [`0x5add7505d7c63751fa5912f005562ed33be084277206594dd98f833517b27df4`](https://testnet.bscscan.com/tx/0x5add7505d7c63751fa5912f005562ed33be084277206594dd98f833517b27df4) |
| 32 | 146937761 | 其他调用者 | [`0x7c6ba88b77d35a876d660355a2bdc69745702314237c5a6cb5e59c7134f540d1`](https://testnet.bscscan.com/tx/0x7c6ba88b77d35a876d660355a2bdc69745702314237c5a6cb5e59c7134f540d1) |
| 33 | 146937787 | 其他调用者 | [`0x709962b1f8aa1a6894d33a156570a6ee9012fa4b4f32f13aca59509e87fe6684`](https://testnet.bscscan.com/tx/0x709962b1f8aa1a6894d33a156570a6ee9012fa4b4f32f13aca59509e87fe6684) |
| 34 | 146937819 | 本次签名地址 | [`0x1c1abb9d14ddcc1ab56e4c230d30f14a75db00211a6ea859f2a5e352939b6ed6`](https://testnet.bscscan.com/tx/0x1c1abb9d14ddcc1ab56e4c230d30f14a75db00211a6ea859f2a5e352939b6ed6) |
| 35 | 146937852 | 其他调用者 | [`0xc5805ff60760330c868ab5b8d5207a04cdff6e6b71a2a9c0730733f060c615fc`](https://testnet.bscscan.com/tx/0xc5805ff60760330c868ab5b8d5207a04cdff6e6b71a2a9c0730733f060c615fc) |
| 36 | 146937877 | 其他调用者 | [`0xe2e9ce1d7e5f3325f91ee87de948b32417edf75341cdd1da59f4e232c9b34824`](https://testnet.bscscan.com/tx/0xe2e9ce1d7e5f3325f91ee87de948b32417edf75341cdd1da59f4e232c9b34824) |
| 37 | 146937912 | 其他调用者 | [`0x5741cc328b0e2edbd319bf71c35ebc12786b44738093fb5e52821fc2b690e23f`](https://testnet.bscscan.com/tx/0x5741cc328b0e2edbd319bf71c35ebc12786b44738093fb5e52821fc2b690e23f) |
| 38 | 146937934 | 本次签名地址 | [`0xbfb3d3cdde23162f233b946bdf7cd8e269fc4206bdee08c06eda5c63631f2cba`](https://testnet.bscscan.com/tx/0xbfb3d3cdde23162f233b946bdf7cd8e269fc4206bdee08c06eda5c63631f2cba) |
| 39 | 146937964 | 其他调用者 | [`0x49944d30eb50f20405a736ffa879e96bcce876d86bd1aee1026e5ba63df53fe3`](https://testnet.bscscan.com/tx/0x49944d30eb50f20405a736ffa879e96bcce876d86bd1aee1026e5ba63df53fe3) |
| 40 | 146937992 | 其他调用者 | [`0xb0a0102b12356c36e13288541e8504ae4a5661b516a03b323923ee64080d4b12`](https://testnet.bscscan.com/tx/0xb0a0102b12356c36e13288541e8504ae4a5661b516a03b323923ee64080d4b12) |

## 命令

每次广播前检查 Chapel chain ID、签名地址和执行所需的 owner 权限。变量由本地环境提供，以下只使用变量名。

```sh
test "$(cast chain-id --rpc-url "$CHAPEL_RPC_URL")" = 97
cast wallet address --private-key "$CHAPEL_PRIVATE_KEY"
export DEPLOYER_PRIVATE_KEY="$CHAPEL_PRIVATE_KEY"
forge test --match-path test/gang3/GangLaunchpad3Layout.t.sol
forge script script/UpgradeGangLaunchpad3.s.sol --chain 97 --rpc-url "$CHAPEL_FORGE_RPC" \
  --broadcast --legacy --with-gas-price 100000000 --slow --non-interactive
```

升级读取 `GANG_PAD`、`GANG_PAD3`、`GANG_ROUTER3`、`GANG_PAD3_BLOCK`、`GANG_GATEWAY`、`GANG_PAD_REGISTRY`、`OWNER` 和 `KEEPER`。

```sh
CHAPEL_STEP=quote forge script script/Pad3ChapelQuoteAcceptance.s.sol:Pad3ChapelQuoteAcceptance \
  --chain 97 --rpc-url "$CHAPEL_FORGE_RPC" --broadcast --legacy --with-gas-price 100000000 --slow --non-interactive
(
  cd gangswap
  forge script script/DeployGangSwapV2.s.sol:DeployGangSwapV2 --chain 97 --rpc-url "$CHAPEL_FORGE_RPC" \
    --broadcast --legacy --with-gas-price 100000000 --slow --non-interactive
  forge script script/DeployGangSwapV2.s.sol:DeployGangSwapV2 --chain 97 --rpc-url "$CHAPEL_FORGE_RPC" \
    --sig 'check(address,address)' "$GANGSWAP_MIGRATOR" "$GANGSWAP_ROUTER"
)
CHAPEL_STEP=register forge script script/Pad3ChapelQuoteAcceptance.s.sol:Pad3ChapelQuoteAcceptance \
  --chain 97 --rpc-url "$CHAPEL_FORGE_RPC" --broadcast --legacy --with-gas-price 100000000 --slow --non-interactive
GANGSWAP_STEP=list forge script script/OpenGangSwapV2.s.sol:OpenGangSwapV2 --chain 97 --rpc-url "$CHAPEL_FORGE_RPC" \
  --broadcast --legacy --with-gas-price 100000000 --slow --non-interactive
GANGSWAP_STEP=open forge script script/OpenGangSwapV2.s.sol:OpenGangSwapV2 --chain 97 --rpc-url "$CHAPEL_FORGE_RPC" \
  --broadcast --legacy --with-gas-price 100000000 --slow --non-interactive
```

部署与开放读取 `GANGSWAP_QUOTE`、`GANGSWAP_V2_OWNER`、`GANGSWAP_V2_FEE_BUCKET`、`GANGSWAP_V2_PAD`、`GANGSWAP_MIGRATOR`、`GANGSWAP_ROUTER` 和 `GANGSWAP_DEPLOY_TXS`。

每个后续广播阶段使用以下命令，依次选择 `curves`、`arena`、`schedule-arena`、`graduate`、`boost`、`window`、`clear`。零额检查后，使用 `CHAPEL_FIXED_RESTORE` 与 `register` 恢复。再执行到期的 `boost`、`closing`、`creator`、`settle-arena`。阶段使用 `QUOTED_TOKEN`、`REWARD_TOKEN`、`ARENA_ID`、`SWAP_PROBE` 等已读回地址和编号。

```sh
forge script script/Pad3ChapelQuoteAcceptance.s.sol:Pad3ChapelQuoteAcceptance \
  --chain 97 --rpc-url "$CHAPEL_FORGE_RPC" --broadcast --legacy --with-gas-price 100000000 --slow --non-interactive
CHAPEL_STEP=fixed-refusal forge script script/Pad3ChapelQuoteAcceptance.s.sol:Pad3ChapelQuoteAcceptance \
  --chain 97 --rpc-url "$CHAPEL_FORGE_RPC" --legacy --with-gas-price 100000000 --slow --non-interactive
```

此次交易的 Forge 广播记录保留在 `broadcast/*/97/` 及 `gangswap/broadcast/DeployGangSwapV2.s.sol/97/`。
