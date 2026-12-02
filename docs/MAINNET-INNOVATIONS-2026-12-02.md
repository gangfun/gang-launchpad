# 主网部署记录 · 创新玩法三件套（Wave 1 + Wave 2 · 2026-12-02）

- **日期**：2026-12-02（Asia/Shanghai）
- **网络**：BSC Mainnet（Chain 56）
- **部署基线**：`origin/main` `71607eb`（已合并 PR #212 / #213 与 GangSwap v2）
- **部署钱包**：`0x4EEdcDF5fab775e10C0D09951b6F59Ab81ba19d3`（nonce `538` → `547`，gas price `0.05 gwei`，部署完成后无任何管理员权限）
- **平台多签 Safe**：`0x2866369F7acEFC9760bdE7779362fae5cD68B41E`（Safe nonce `68` → `69`，已执行）
- **上线状态**：**已全部主网生效并完成升级后链上读回核对（2026-12-02）**
- **操作手册**：[`docs/DEPLOY-RUNBOOK-2026-12-01.md`](DEPLOY-RUNBOOK-2026-12-01.md)

---

## 一、Wave 1：零升级外挂合约（已部署并全部通过 BscScan 源码验证）

### 1.1 Wave 1B · 玻璃房开闸（`GangPreGateVault`）
- 零升级、零 Safe 依赖，部署即可使用。
- 广播记录：`broadcast/DeployGangPreGateVault.s.sol/56/run-latest.json`

| 合约 | 地址 | 交易 | 区块 | Gas | 源码验证 |
|---|---|---|---|---:|---|
| `GangPreGateVault` | [`0x6756EF4EcC9865e63712CE5b5f4add91c1Ec7386`](https://bscscan.com/address/0x6756EF4EcC9865e63712CE5b5f4add91c1Ec7386) | `0xdeb0f6e914241b08829da7d5379b084be365ff8a6c2e27f9e088076ca8afdb07` | 136983835 | 2,004,547 | BscScan Verified |

构造参数：`pad = 0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29`，`keeper = 0xB6f1F1BFb92476Abb0998B425dE0deC5F927cFc7`（开闸前 30 秒防夹击优先执行，之后完全无许可）。

### 1.2 Wave 1A · 指名悬赏认领（`GangClaimRegistry` + `GangClaimModuleFactory`）
- 广播记录：`broadcast/DeployGangClaimModuleFactory.s.sol/56/run-latest.json`

| 合约 | 地址 | 交易 | 区块 | Gas | 源码验证 |
|---|---|---|---|---:|---|
| `GangClaimRegistry` | [`0xb70F86715b6f3f931449eFfdcDD21A8640CA98d5`](https://bscscan.com/address/0xb70F86715b6f3f931449eFfdcDD21A8640CA98d5) | `0x7346fb12f9301c749e6f01e48ffbb9534ccd8972919951ce1c724943ffd7579f` | 136983911 | 428,068 | BscScan Verified |
| `GangClaimModuleFactory` | [`0x7De1AB4f48EabC76845864011a46d0756753d7AB`](https://bscscan.com/address/0x7De1AB4f48EabC76845864011a46d0756753d7AB) | `0x1d16f9f9f35ca57fb81352ed83d5fbf069bd0107df1ee6f1e240ab3256faac72` | 136983916 | 4,362,474 | BscScan Verified |
| `GangClaimModule`（实现） | [`0x6f41CA63ff462c525ae2409a8BFAa3750009d77c`](https://bscscan.com/address/0x6f41CA63ff462c525ae2409a8BFAa3750009d77c) | （工厂构造内创建） | 136983916 | — | BscScan Verified |

初始角色参数：
- `Registry.owner`：`0x2866369F7acEFC9760bdE7779362fae5cD68B41E`（平台 Safe）
- `Registry.attester`：`0xB6f1F1BFb92476Abb0998B425dE0deC5F927cFc7`（无资金权限，Safe 可随时 `setAttester` 切换）
- `Registry.guardian`：`0x2866369F7acEFC9760bdE7779362fae5cD68B41E`（仅可在 6 小时挑战期内驳回无效认领）
- `Registry.challengeWindow`：`21600` 秒（6 小时）
- `gangQuote`：`0x0c6302401aa5325C2E36F170f52C00B1d220B405`（主网 GANG）

---

## 二、Wave 2：`GangLaunchpad3` 新实现与 `Pad3ArenaModule`（已部署并全部通过源码验证）

- 升级前探针复核（`python3 -I script/pad3-upgrade-probes.py`）：主网在线 **1,176** 个代币（曲线 1,124 / 打新 1 / 飞轮 2 / GangSwap 49；90 个 Agent 窗；1 个毕业奖励；4 个推广分成均无绑定；0 个底仓币），`PAD3_PROMOTE_PROBES=""`、`PAD3_BASE_PROBES=""`。
- 广播记录：`broadcast/UpgradeGangLaunchpad3.s.sol/56/run-latest.json`（只部署新实现与模块，**线上代理尚未切换**，等待多签执行）。
- 复用了线上既有库（`PoolCheck` `0xd2B1…bDb3`、`LegacyRoute` `0xC0fA…cC8c`、`FairLogic` `0xC546…4cFb`、`FlywheelLogic` `0x7AD0…7e1c`、`FlywheelPostLogic` `0x5048…5f10`）与既有飞轮依赖（`PAD3_FLY_HANDLER=0x7De9…3ba0`、`PAD3_FLY_VAULT_CORE=0x9d90…767E`）。

| # | 合约 | 地址 | 交易 | 区块 | Gas | 源码验证 |
|---|---|---|---|---|---:|---|
| 1 | `CurveLogic3` | [`0xe9770d6e463254F281a7DAc7c19cC4f3b94a080F`](https://bscscan.com/address/0xe9770d6e463254F281a7DAc7c19cC4f3b94a080F) | `0xc25b30ae9dfc329b3da705794e83904b680d67fa758a001234a44c1249e10519` | 136985781 | 4,782,060 | BscScan + Sourcify |
| 2 | `Pad3FlyModule` | [`0x3F4ec23eA1b7465aC3c93F7693F773D1464A08F7`](https://bscscan.com/address/0x3F4ec23eA1b7465aC3c93F7693F773D1464A08F7) | `0x86362d89d3dbbcf4c966745d5f7a1e877df1a9371c8631416ad135fd957c539e` | 136985784 | 4,816,115 | BscScan Verified |
| 3 | `Pad3GradModule` | [`0x1ce339bb2dEF6899578700E27d940e5c8472fb28`](https://bscscan.com/address/0x1ce339bb2dEF6899578700E27d940e5c8472fb28) | `0x2520a83050c55ed1f2e33ddd0f8c16d3856aa18482d60c47dd5accd79a544791` | 136985786 | 2,086,207 | BscScan Verified |
| 4 | `Pad3ArenaModule` | [`0x56e51E85a63264ecf6783eed07f86A50F0fF1E9B`](https://bscscan.com/address/0x56e51E85a63264ecf6783eed07f86A50F0fF1E9B) | `0x3b68aeecd2a8334c2e95c703142acbfe4fb38dc6a0d5a2a60a05dad8623bd007` | 136985788 | 3,078,936 | BscScan Verified |
| 5 | `Pad3Module` | [`0x38127882439bc1D6d9d4A6cD65fAf875489E814B`](https://bscscan.com/address/0x38127882439bc1D6d9d4A6cD65fAf875489E814B) | `0xd0d2e0fb4c7d146f761db28ca3500bd28e6b85d473587e6f9254c5f035d3c4af` | 136985791 | 5,396,905 | BscScan Verified |
| 6 | `GangLaunchpad3`（新实现） | [`0x7748872d359aaf29F029863344359888cB2dbD0A`](https://bscscan.com/address/0x7748872d359aaf29F029863344359888cB2dbD0A) | `0x2d45181251dc5b5c48289c631139880612e87c5d50b2b50661f1d827ac145496` | 136985794 | 4,984,438 | BscScan Verified |

总部署消耗：`25,144,661 gas`（≈ `0.001257 BNB` `@ 0.05 gwei`）。

---

## 三、Safe 多签批次（已执行并完成主网读回核对）

- **主网执行交易**：[`0x2cc49403dd6593d0dffb70125af4bce52aba13815b3c755f72f474ac508172ac`](https://bscscan.com/tx/0x2cc49403dd6593d0dffb70125af4bce52aba13815b3c755f72f474ac508172ac)（区块 `136988480`，Safe nonce `68` → `69`）
- **执行批次文件**：[`MAINNET-INNOVATIONS-ALL-IN-ONE-SAFE-BATCH-2026-12-02.json`](MAINNET-INNOVATIONS-ALL-IN-ONE-SAFE-BATCH-2026-12-02.json)（SHA-256 `3c38ddefb96bc66dad781511a11c062a8ed50b2d64b3da7e92583e33e28bc30d`）
- **同步归档的拆分批次**：
  1. Wave 1 授权：[`MAINNET-WAVE1-CLAIM-SAFE-BATCH-2026-12-02.json`](MAINNET-WAVE1-CLAIM-SAFE-BATCH-2026-12-02.json)（SHA-256 `b38892c62e0b4a79e5eb325fbb65d8a0e619fd51a01fb4c8a5401d2a74999c9c`）
  2. Wave 2 升级：[`MAINNET-WAVE2-UPGRADE-SAFE-BATCH-2026-12-02.json`](MAINNET-WAVE2-UPGRADE-SAFE-BATCH-2026-12-02.json)（SHA-256 `1eb32c0c850e9380459f1bcd0b197a9a30f03b97ce67c19ed98b6d05a9772a1b`）
  3. Wave 2 初始化：[`MAINNET-WAVE2-ARENA-INIT-SAFE-BATCH-2026-12-02.json`](MAINNET-WAVE2-ARENA-INIT-SAFE-BATCH-2026-12-02.json)（SHA-256 `c49909eb4d04c8e674af1f94a516e44dc4e7bc3e174fa46598b518f180b64673`）

| # | 目标合约 | 调用 | Fork 实测 Gas |
|---|---|---|---:|
| 1 | `GangHandlerAdmin` `0xC833…Af76` | `setFactory(0x7De1AB4f48EabC76845864011a46d0756753d7AB, true)` | 97,584 |
| 2 | `ProxyAdmin` `0xCe83…df48` | `upgradeAndCall(0x2bEb…AB29, 0x7748872d359aaf29F029863344359888cB2dbD0A, 0x)` | 37,347 |
| 3 | `GangLaunchpad3` `0x2bEb…AB29` | `setArenaDeps(0x3464…1Af4, 0xC833…Af76, 0xc128…3194)` | 108,575 |
| 4 | `GangLaunchpad3` `0x2bEb…AB29` | `setArenaCurator(0xB6f1…cFc7, true)` | 63,296 |
| 5 | `GangLaunchpad3` `0x2bEb…AB29` | `setArenaOpen(true, false)` | 45,630 |

### 升级后主网链上读回核对（区块 `136988508`）
- `GangHandlerAdmin.isFactory(0x7De1AB4f48EabC76845864011a46d0756753d7AB)` = `true`
- `GangLaunchpad3` ERC-1967 实现槽 = `0x7748872d359aaf29F029863344359888cB2dbD0A`
- `GangLaunchpad3.module()` = `0x38127882439bc1D6d9d4A6cD65fAf875489E814B`，`Pad3Module.arenaModule()` = `0x56e51E85a63264ecf6783eed07f86A50F0fF1E9B`
- `GangLaunchpad3.owner()` = Safe `0x2866369F7acEFC9760bdE7779362fae5cD68B41E`，`pendingOwner()` = `0x0`
- `GangLaunchpad3.arenaConfig()` = `(open=true, permissionless=false, seedVault=0x3464aa1097Aa46502Db847E4c6d0A2D52a871Af4, handlerAdmin=0xC833CEC2B283759003945C0Bf8C048aB1949Af76, buybackFactory=0xc1282e7Fd3DFa5e00e74E9EbF8c54fFfB5763194)`
- `GangLaunchpad3.isArenaCurator(0xB6f1F1BFb92476Abb0998B425dE0deC5F927cFc7)` = `true`
- `GangLaunchpad3.arenaCount()` = `0`
- `GangPreGateVault.pad()` = `0x2bEb…AB29`，`keeper()` = `0xB6f1…cFc7`
- `GangClaimRegistry`：`owner = Safe`，`attester = 0xB6f1…cFc7`，`guardian = Safe`，`challengeWindow = 21600`
- 既有主网代币 `0x09bB6Ce8b9fa670EA91413D6Fb1167DDEb07abCD` `getTokenInfo` 读回与升级前完全一致。

---

## 四、配套配置同步

- CLI 主网地址已回填：[`skill/gang-cli/src/gangpad.js`](../skill/gang-cli/src/gangpad.js)（`claimFactory`、`preGateVault`）
- 前端玻璃房默认主网地址已回填：[`web/src/pages/Glasshouse.jsx`](../web/src/pages/Glasshouse.jsx)
- 后端一键编排模板已回填主网地址：[`backend/innovations.env.example`](../backend/innovations.env.example)
