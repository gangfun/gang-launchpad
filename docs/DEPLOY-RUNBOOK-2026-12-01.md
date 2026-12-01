# Gang 创新玩法部署与验收手册（Runbook · 2026-12-01）

覆盖本轮三大功能在 **BSC Testnet (Chain 97)** 与 **BSC Mainnet (Chain 56)** 的分波部署、Safe 授权、服务上线与端到端验收：

- **Wave 1（零升级 `GangLaunchpad3`，可当天上线）**：
  - ② 指名悬赏认领（`GangClaimRegistry` + `GangClaimModuleFactory` + `backend/claim-attester`）
  - ④ 玻璃房开闸（`GangPreGateVault`）
- **Wave 2（增量升级 `GangLaunchpad3` 代理实现）**：
  - ① AI 斗兽场 / 代币大逃杀（`Pad3ArenaModule`）

> ⚠️ **安全纪律**：所有私钥、RPC Key、API Token 仅通过环境变量注入，绝不写入仓库或日志。主网广播前必须显式设置 `GANG_MAINNET_OK=true`。

---

## 一、Wave 1A：② 指名悬赏认领（Claim-or-Burn）

### 1.1 部署合约（Testnet / Mainnet）
必需环境变量：
- `DEPLOYER_PRIVATE_KEY`：部署者私钥
- `HANDLER_ADMIN`：`GangHandlerAdmin` 地址（主网 3.0 为 `0xC833CEC2B283759003945C0Bf8C048aB1949Af76`）
- `CLAIM_ATTESTER`：链下验证服务签发地址（专职热签，无资金权限）
- `CLAIM_GUARDIAN`：哨兵地址（仅可在 6 小时挑战期内驳回无效认领，无资金权限）
- `CLAIM_CHALLENGE_WINDOW`（可选，默认 `21600` = 6h；测试网可设 `3600` = 1h）
- 主网加设：`GANG_MAINNET_OK=true`

```bash
# Testnet (Chain 97) — 脚本会自动检查 wiring + checkCode，并在 deployer 拥有 admin 时自动 setFactory
forge script script/DeployGangClaimModuleFactory.s.sol:DeployGangClaimModuleFactory \
  --rpc-url "$BSC_TESTNET_RPC" --broadcast --slow

# Mainnet (Chain 56) — 脚本会打印 1 笔 Safe 批处理 calldata: GangHandlerAdmin.setFactory(factory, true)
GANG_MAINNET_OK=true forge script script/DeployGangClaimModuleFactory.s.sol:DeployGangClaimModuleFactory \
  --rpc-url "$BSC_MAINNET_RPC" --broadcast --slow
```

> 主网部署后，用 Safe 执行脚本输出的 `GangHandlerAdmin.setFactory(<CLAIM_FACTORY>, true)`，也可用内置工具直接生成 Safe Transaction Builder JSON 批处理文件：
> ```bash
> node scripts/gen-wave1-safe-batch.mjs \
>   --factory "$CLAIM_FACTORY" \
>   --out docs/MAINNET-WAVE1-CLAIM-SAFE-BATCH.json
> ```

### 1.2 启动 `backend/claim-attester` 服务
```bash
cd backend/claim-attester
npm ci
PORT=8787 \
CHAIN_ID=56 \
RPC_URL="$BSC_MAINNET_RPC" \
CLAIM_FACTORY="$CLAIM_FACTORY" \
CLAIM_ATTESTER_PRIVATE_KEY="$CLAIM_ATTESTER_PRIVATE_KEY" \
GITHUB_TOKEN="$GITHUB_TOKEN" \
node src/index.js
```
健康检查：`curl -s http://127.0.0.1:8787/health`

> **币安广场验证说明（已实测确认）**：币安广场官方 OpenAPI（`/bapi/composite/v1/public/pgc/openApi/content/add`）仅开放**发帖**，不提供公开免登的 `content/detail` 读取接口（实测返回 `404`）。因此一期自动核验直接主打 **X (`publish.twitter.com/oembed`) + GitHub (`api.github.com`)**；后续若接入币安合作方或内部结构化读接口，只需配置环境变量 `BINANCE_SQUARE_DETAIL_API=https://.../post/{postId}` 即可无改动启用币安广场自动认领。

### 1.3 测试网端到端验收
```bash
# Phase 1: 克隆模块 + 创建 0xabcd 悬赏币 + 绑定 + fundBnb(0.02) + EIP-712 requestClaim
PHASE=1 CLAIM_FACTORY="$TESTNET_CLAIM_FACTORY" \
  forge script script/ClaimBountyTestnetAcceptance.s.sol:ClaimBountyTestnetAcceptance \
  --rpc-url "$BSC_TESTNET_RPC" --broadcast --slow

# 等待 challengeWindow（测试网 1h）到达 UNLOCK_AT 后执行 Phase 2: finalizeClaim 并校验全额 WBNB 到账
PHASE=2 MODULE="$MODULE" \
  forge script script/ClaimBountyTestnetAcceptance.s.sol:ClaimBountyTestnetAcceptance \
  --rpc-url "$BSC_TESTNET_RPC" --broadcast --slow
```

---

## 二、Wave 1B：④ 玻璃房开闸（`GangPreGateVault`）

### 2.1 部署合约（零升级，无需任何 Safe 权限）
可选环境变量：
- `PREGATE_KEEPER`：开闸后前 30 秒优先执行地址（带紧滑点 `minTokensOut` 防止第三方夹击；传 `0x0` 则完全无许可）

```bash
# Testnet (Chain 97)
PREGATE_KEEPER="$KEEPER_ADDR" forge script script/DeployGangPreGateVault.s.sol:DeployGangPreGateVault \
  --rpc-url "$BSC_TESTNET_RPC" --broadcast --slow

# Mainnet (Chain 56)
GANG_MAINNET_OK=true PREGATE_KEEPER="$KEEPER_ADDR" \
  forge script script/DeployGangPreGateVault.s.sol:DeployGangPreGateVault \
  --rpc-url "$BSC_MAINNET_RPC" --broadcast --slow
```

### 2.2 测试网端到端验收
```bash
# Phase 1: 创建 2 分钟 Agent 窗代币 + 排队 0.05 BNB + 测撤单退款 + 重新排队
PHASE=1 PREGATE_VAULT="$TESTNET_PREGATE_VAULT" \
  forge script script/PreGateTestnetAcceptance.s.sol:PreGateTestnetAcceptance \
  --rpc-url "$BSC_TESTNET_RPC" --broadcast --slow

# 等待 2 分钟到 OPEN_AT 后执行 Phase 2: 开闸批量买 + 未毕业内盘按份额退出 + 回收 BNB
PHASE=2 PREGATE_VAULT="$TESTNET_PREGATE_VAULT" TOKEN="$TOKEN" DEPOSITOR="$DEPOSITOR" \
  forge script script/PreGateTestnetAcceptance.s.sol:PreGateTestnetAcceptance \
  --rpc-url "$BSC_TESTNET_RPC" --broadcast --slow
```

---

## 三、Wave 2：① AI 斗兽场（`Pad3ArenaModule`）

### 3.1 增量升级 `GangLaunchpad3` 实现
`Pad3ArenaModule` 通过 `Pad3Impl` 随 `Pad3Module` 与 `GangLaunchpad3` 新实现一起部署，并由 `DeployGangLaunchpad3` / `UpgradeGangLaunchpad3` 完成全量字节码、依赖库与存储布局校验：

```bash
# 本地升级前必跑的布局与升级回归检查
forge test --match-path "test/gang3/(GangLaunchpad3Layout|Pad3Upgrade|Pad3Arena|Pad3AgentWindow|Pad3GradReward|Pad3MixedSolvency).t.sol"
```

升级完成后，由 `GangLaunchpad3` Owner（测试网 deployer / 主网 Safe）执行 3 笔初始化配置：
1. `setArenaDeps(seedVault, handlerAdmin, buybackFactory)`（其中 `seedVault` 不可为 `pad` 自身，`buybackFactory` 为 `buyback-burn-v4` 工厂）
2. `setArenaCurator(officialCurator, true)`
3. `setArenaOpen(true, false)`（一期开启策展人白名单模式，由运营按活动节奏灵活开赛）

### 3.2 启动运营活动后台服务（`backend/arena-campaigns`）
用于像帮派战争一样在后台灵活配置红蓝活动（预告、置顶、绑定链上 `arenaId`、收官归档），不绑定固定黄金档时间：
```bash
cd backend/arena-campaigns
PORT=8788 \
ARENA_ADMIN_TOKEN="$ARENA_ADMIN_TOKEN" \
ARENA_CAMPAIGNS_DATA="/var/lib/gang/arena-campaigns.json" \
node src/index.js
```
健康检查：`curl -s http://127.0.0.1:8788/health`

运营日常操作流：
1. 在 `/arena/admin`（输入 `ARENA_ADMIN_TOKEN`）新建活动并设为 `UPCOMING` 预热；
2. 正式开战时用 CLI 创建不限时擂台（默认 `--duration 0`，也可指定 `30..43200` 分钟）：
   ```bash
   gang arena create --sides "DeepSeek Red:DSR,Claude Blue:CLB" --grad 9 --duration 0 --seed 0.2 --from "$CURATOR"
   ```
3. 将返回的 `arenaId` 填回 `/arena/admin` 并将活动状态切为 `LIVE`；
4. 若某方先毕业自动 KO，直接结算；若需运营主动收官，在 `/arena` 页面点击 **Start 5m Final Sprint / Close Now** 或执行：
   ```bash
   gang arena close --id "$ARENA_ID" --countdown 300 --from "$CURATOR"  # 发起 5 分钟冲刺（支持加时）
   gang arena close --id "$ARENA_ID" --countdown 0 --from "$CURATOR"    # 立即截止，随后调用 gang arena settle
   ```

### 3.3 测试网端到端验收（30 分钟赛程）
```bash
# Phase 1: 克隆双边 100% GangBuybackSplitter + 开 1v1 擂台（30m 时长 / 1m Agent 窗 / 2% 逃兵税 / 0.04 BNB 种子）
PHASE=1 GANG_PAD3="$TESTNET_PAD3" BUYBACK_FACTORY="$TESTNET_BB_FACTORY" \
  forge script script/ArenaTestnetAcceptance.s.sol:ArenaTestnetAcceptance \
  --rpc-url "$BSC_TESTNET_RPC" --broadcast --slow

# Phase 2（1 分钟 OPEN_AT 后）: 普通钱包双边买入 + 卖出一半蓝方验证 2% 逃兵税与 trySell 精确报价
PHASE=2 GANG_PAD3="$TESTNET_PAD3" ARENA_ID="$ARENA_ID" TRADER="$TRADER" \
  forge script script/ArenaTestnetAcceptance.s.sol:ArenaTestnetAcceptance \
  --rpc-url "$BSC_TESTNET_RPC" --broadcast --slow

# Phase 3（30 分钟 END_AT 后）: 结算擂台 + 校验赢家战利品销毁与解锁 + 败方冻结与 30% BNB 退款
PHASE=3 GANG_PAD3="$TESTNET_PAD3" ARENA_ID="$ARENA_ID" TRADER="$TRADER" \
  forge script script/ArenaTestnetAcceptance.s.sol:ArenaTestnetAcceptance \
  --rpc-url "$BSC_TESTNET_RPC" --broadcast --slow
```

---

## 四、前端与 CLI 配置同步

### 前端 (`web/.env.production`)
```bash
VITE_CHAIN_ID=56
VITE_PAD3=0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29
VITE_CLAIM_ATTESTER_URL=https://claim-api.gang.fun
VITE_ARENA_API_URL=https://arena-api.gang.fun
VITE_PREGATE_VAULT=<MAINNET_PREGATE_VAULT>
```

### CLI (`@gangfun/cli`)
上线后将主网/测试网地址写入 `skill/gang-cli/src/gangpad.js`（或先通过环境变量验证）：
- `GANG_CLAIM_FACTORY` / `GANG_TESTNET_CLAIM_FACTORY`
- `GANG_PREGATE_VAULT` / `GANG_TESTNET_PREGATE_VAULT`

### 一键编排三大后端服务（Docker Compose）
可用 [docker-compose.innovations.yml](../backend/docker-compose.innovations.yml) 一键拉起 `claim-attester`（8787）、`arena-campaigns`（8788，持久化卷）与 `keeper`（默认 dry-run）：
```bash
cp backend/innovations.env.example backend/.env.innovations
# 按部署产物填写 CLAIM_FACTORY / PREGATE_VAULT / CLAIM_ATTESTER_PRIVATE_KEY / ARENA_ADMIN_TOKEN
docker compose -f backend/docker-compose.innovations.yml --env-file backend/.env.innovations up -d --build
```

### Keeper 巡检服务（`backend/keeper`）
默认 dry-run；传 `--broadcast` 或 `KEEPER_BROADCAST=true`（搭配无管理员权限的低余额 Gas 钱包 `KEEPER_PRIVATE_KEY`）开启自动上链：
```bash
cd backend/keeper
npm ci
CHAIN_ID=56 \
RPC_URL="$BSC_MAINNET_RPC" \
PAD3=0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29 \
PREGATE_VAULT="$MAINNET_PREGATE_VAULT" \
CLAIM_FACTORY="$MAINNET_CLAIM_FACTORY" \
KEEPER_BROADCAST=true \
KEEPER_PRIVATE_KEY="$KEEPER_PRIVATE_KEY" \
node src/index.js
```
覆盖三类自动任务：
- `GangClaimModule`：自动读取 `CLAIM_FACTORY.modules()`，调用 `previewWork()` 并在 `due == true` 时执行 `work(minOut)`（毕业同步、到期自动付款、逾期转销毁及 TWAP 分块回购）。
- `GangPreGateVault`：扫描近期 `allTokens`（及 `PREGATE_TOKENS`），对 `canExecute(token)` 以 `pad.tryBuy` 报价减 `PREGATE_SLIPPAGE_BPS`（默认 1%）调用 `execute(token, minTokensOut)`；对 `needsRefundFlip(token)` 自动翻转至 `REFUND_ONLY`。
- `Pad3ArenaModule`：扫描近期 `arenaCount()`，对 `canSettleArena(arenaId)` 为真的擂台立即调用 `settleArena(arenaId)`。
