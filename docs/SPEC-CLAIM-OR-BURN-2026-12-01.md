# 规格草案 · 指名悬赏认领模块（`GangClaimModule` · Claim-or-Burn）

- 日期：2026-12-01
- 状态：**已定案并进入合约实现与测试阶段**（见 §8 定案）
- 范围：GangLaunchpad 3.0 V3 有税曲线币的收款模块（`claim-burn-v1`）
- 关联代码：[IGangRecipientModule.sol](../src/gang/interfaces/IGangRecipientModule.sol)、[GangHandlerAdmin.sol](../src/gang/GangHandlerAdmin.sol)、[GangBuybackSplitter.sol](../src/gang/GangBuybackSplitter.sol)、[GangClaimRegistry.sol](../src/gang/GangClaimRegistry.sol)、[GangClaimModule.sol](../src/gang/GangClaimModule.sol)、[GangClaimModuleFactory.sol](../src/gang/GangClaimModuleFactory.sol)
- 改动侵入度：**0 改动 `GangLaunchpad3` 与 `GangTaxHandler`**，仅部署新模块工厂 + 注册表，由 Safe 在 `GangHandlerAdmin` 执行 `setFactory(factory, true)` 放行

---

## 1. 一句话与为什么

**把“给 dev 分税”改造成“给站外大 V / 币安广场红人 / 爆火 GitHub 开源作者开一张带倒计时的链上巨额支票”：**

- 发币时把 80%–100% 的创作者外盘税（及社区自愿打赏的种子金）锁入目标人物专属的链上认领金库；
- **结局 A（认领）**：倒计时内，本人通过公开发帖/仓库签名完成验证，即可一键提走全部累积 BNB，并永久接管后续外盘税收益；
- **结局 B（过期销毁）**：倒计时结束仍未认领，任何人可触发 `expire()`，金库里的全部 BNB 与后续全部税收永久切换为 **100% 分块市价回购销毁本币**！

### 为什么能带来爆发式自然流量
1. **双结局必出戏**：本人来领 → 他一定会发推/发币安广场晒单，给 Gang 带来顶级免费曝光；本人不领 → 变成全网围观的“巨额自动回购逼空倒计时”。
2. **把持币社区变成 0 成本 BD 大军**：持币人有极强动机拿着动态支票图去对方 X / GitHub Issue / 币安广场评论区狂 `@` 他：“你在 `gang.fun` 有 18.6 BNB 待领取，还剩 48 小时过期销毁！”。
3. **差异化切入 BSC + AI 开源圈**：除 X 之外，重点打通 **GitHub 爆火 AI 开源仓库** 与 **币安广场创作者**，完美契合 Gang 的 AI Agent + 币安生态定位。

---

## 2. 合约组件与架构

包含 3 个小巧清晰的合约（严格遵循 Gang 模块无 owner / 不可升级克隆惯例）：

1. **`GangClaimRegistry`（Safe 拥有，极小参数表）**
   - 仅存储：`attester`（验证签名公钥地址）、`guardian`（挑战期哨兵地址，仅能驳回争议认领，**无权转走任何资金**）、`challengeWindow`（初始默认 **`6 hours`**，合约允许范围 **`[1 hours, 72 hours]`**）。
   - 为什么需要 Registry：让已部署的 EIP-1167 克隆在 `attester` 私钥轮换或高额赏金需要上调挑战期时仍可无缝生效，同时严格隔离资金权限。
2. **`GangClaimModule`（实现 `IGangRecipientModule`，EIP-1167 克隆）**
   - 每个币一个独立克隆，创建时写死所有经济参数与目标哈希，**发币人与平台均不可篡改**。
   - 内置 `GangBuybackSplitter`（v4）同款 TWAP 分块回购销毁逻辑（`CHUNK_GAP = 4 min`、`CHUNK_MAX_BPS = 50`、`TWAP_WINDOW = 10 min`、`MAX_PRICE_RISE_BPS = 200`），无缝复用现有 keeper。
3. **`GangClaimModuleFactory`（无 owner、不可升级）**
   - `create(...)` 校验调用者为 Agent，使用 `Clones.cloneDeterministic` 部署克隆，调用 `GangHandlerAdmin.listModule(clone, "claim-burn-v1")`。

---

## 3. 核心参数与状态机

### 3.1 克隆初始化固定参数（不可修改）
| 参数 | 约束 | 说明 |
|---|---|---|
| `targetToken` | `!= 0`（CREATE2 预计算地址） | 绑定的唯一 V3 曲线币（参考 `GangFloorModule` 的 K-13 约束，防跨币挪用） |
| `targetQuote` | 白名单报价币（默认 WBNB） | 悬赏与回购计价币 |
| `platform` | `1=X`, `2=GitHub`, `3=BinanceSquare` | 目标外部平台 |
| `targetIdHash` | `bytes32 != 0` | `keccak256(abi.encodePacked(platform, ":", normalizedLowercaseId))` |
| `claimDuration` | `[3 days, 30 days]` | 认领窗口期（从**绑定时刻**或**毕业时刻**起算，见 §3.3） |
| `creatorBps` | `[0, 2000]`（0%–20%） | 发币人最多分走外盘税的 20%，**至少 80% 强制归悬赏金库**；社区 `fund()` 100% 归金库 |

### 3.2 状态机

```
PENDING ──(本人提交 attester 签名)──> CLAIM_REQUESTED ──(满 24h 无异议)──> CLAIMED
   │                                       │
   │                                       └──(挑战期内 guardian 驳回)──> PENDING
   │
   └──(超过 claimDeadline 未提交有效认领)──> BURNING（永久 100% 回购销毁）
```

### 3.3 资金来源与时间轴细节
1. **资金双来源（开盘就有钱，不枯等毕业）**：
   - **社区/dev 种子打赏 `fund(amount)`**：任何人随时可往模块注入 `targetQuote`（支持 WBNB 附带原生 BNB 入口），**100% 进入 `bountyHeld`**（不按 `creatorBps` 分给 dev）。
   - **外盘交易税**：毕业后由 `GangTaxHandler` 照常推送到模块，触发 `split()` 时按 `creatorBps` 拆分给 `dev`（推不过则记 `devOwed` 拉取式），其余 `10000 - creatorBps` 进入 `bountyHeld`。
2. **截止时间 `claimDeadline` 怎么算？**
   - 建币绑定时先设 `ungradDeadline = boundAt + 30 days`（防币永远毕不了业导致种子赏金卡死）；
   - 一旦毕业首次被任何调用感知（`pair != 0`），锁定 `claimDeadline = gradAt + claimDuration`（如毕业后 7 天或 14 天）；
   - **关键体验优化**：在币**毕业之前**，如果已有社区种子赏金 `bountyHeld > 0`，目标人物**同样可以提前来认领**！只要他一发帖领走种子赏金，流量瞬间就能把内盘推毕业！
3. **认领流程（去黑箱、全网可审计）**：
   - **Step 1 公开声明**：目标本人在对应平台公开发布标准验证文案（例如 GitHub 仓库根目录/Gist、X 公开推文、币安广场公开短帖），内容包含：`Claiming Gang bounty for <token> to <claimantAddress> (nonce <n>)`。
   - **Step 2 签发凭证**：验证服务读取公开页面并校验账号身份与发帖内容，签发 EIP-712 凭证：`ClaimAttestation(address module, address claimant, bytes32 proofUrlHash, uint64 expiresAt, uint256 nonce)`（绑定链 ID 与 `module` 地址防重放）。
   - **Step 3 发起认领（`requestClaim`）**：任何人可携带签名上链，记录 `pendingClaimant`（允许任意普通 BSC 地址，**不要求 Agent ID**）、`proofUrlHash`、`claimUnlockAt = now + challengeWindow`，进入 `CLAIM_REQUESTED` 并抛出事件（页面立即置顶公示验证帖子链接）。
   - **Step 4 公示挑战期**：默认 `6 小时` 内全网可见验证链接；若发现盗号/验证服务异常，`guardian` 可调 `rejectClaim(reason)` 打回 `PENDING`（`nonce++`）。
   - **Step 5 终局提款（`finalizeClaim`）**：挑战期满后，任何人（含 keeper 的 `work()`）可调用完成结算，状态永久变为 `CLAIMED`，`beneficiary = pendingClaimant`，金库内全部 `bountyHeld` 立即打给 `beneficiary`；此后每笔新到账税收（扣完 `creatorBps`）直接归 `beneficiary`。
4. **过期销毁流程（`expire()`）**：
   - 条件：`state == PENDING` 且（已毕业且 `block.timestamp >= claimDeadline`，或未毕业且 `block.timestamp >= boundAt + 30 days`）。
   - 状态永久置为 `BURNING`。
   - 若已毕业：`bountyHeld` 全部转入 `buybackLeft`，后续由 keeper/任何人调 `work(minOut)` / `burnChunk(minOut)` 按 `GangBuybackSplitter` 的 TWAP 分块规则持续买回并烧毁到 `0xdead`；后续所有新税收扣除既定 `creatorBps` 后 100% 进回购销毁。
   - 若超过 `30 days` 仍未毕业（无交易对可回购）：将未毕业的种子赏金直接转入 `0xdead`（对齐 `GangBond` 约定，杜绝平台截留争议；若后续毕业新到账税收仍走 `burnChunk` 回购销毁）。

---

## 4. 合约接口设计

```solidity
interface IGangClaimModule is IGangRecipientModule {
    enum ClaimState { PENDING, CLAIM_REQUESTED, CLAIMED, BURNING }

    event Funded(address indexed from, uint256 amount, uint256 bountyHeld);
    event ClaimRequested(address indexed claimant, bytes32 proofUrlHash, uint64 unlockAt);
    event ClaimRejected(address indexed claimant, string reason);
    event ClaimFinalized(address indexed beneficiary, uint256 paidAmount);
    event ExpiredToBurn(uint256 toBuyback, bool graduated);
    event BurnedChunk(uint256 quoteIn, uint256 tokensBurned);

    function fund(uint256 amount) external;
    function fundBnb() external payable;
    function requestClaim(address claimant, bytes32 proofUrlHash, uint64 expiresAt, bytes calldata sig) external;
    function rejectClaim(string calldata reason) external;
    function finalizeClaim() external;
    function expire() external;
    function burnChunk(uint256 minTokensOut) external;
    function releaseBeneficiary() external;
    function releaseDev() external;
}
```

---

## 5. 安全边界与防作恶清单

| 风险点 | 防御措施 |
|---|---|
| **Attester 私钥泄露被盗领** | 1. 强制 24 小时 `CLAIM_REQUESTED` 公示期 + 链上存 `proofUrlHash`；2. 监控脚本一旦发现链上 `ClaimRequested` 对应的公开验证帖不存在或已被删，立即告警并由 `guardian` 调 `rejectClaim` 拦截；3. Safe 可随时在 `GangClaimRegistry` 替换 `attester` |
| **大 V 账号临时被黑冒领** | 同样依赖 24 小时公示期 + 社区盯着评论区举报机制；只要在 24h 内被发现异常即可一键驳回 |
| **临近截止时间恶意提交假认领卡死 `expire`** | 只有有效 `attester` 签名能进入 `CLAIM_REQUESTED`；若驳回时已超过 `claimDeadline`，直接允许立刻 `expire()` |
| **过期回购时遭 MEV 夹子收割** | 直接沿用 `GangBuybackSplitter` v4 的 4 分钟间隔 + 单块上限池子 0.5% + 10 分钟 TWAP 偏离 ≤2% 校验 |
| **发币人建假小号自导自演领钱刷榜** | 链上无许可，但前端「悬赏榜」与官方推流施加白名单/门槛过滤（如 GitHub Star ≥ 500、X 蓝标且粉丝 ≥ 10k、币安广场认证创作者） |
| **发币人乱绑定别人的币** | 克隆初始化即写死 `targetToken`（CREATE2 预测地址）与 `targetQuote`，`bind()` 强校验一致性，参考 `GangFloorModule` |

---

## 6. 前端、分享卡片与 CLI 联动

### 6.1 链上动态支票（核心病毒物料）
- 专属路由：`gang.fun/claim/<platform>/<handle>`（支持按同一目标聚合多笔悬赏总额！）。
- 动态 OpenGraph 分享图（贴进 X / TG / 币安广场自动展开成“银行支票”卡片）：
  - 收款人头像 + 平台徽章（GitHub / X / Binance Square）
  - 超大加粗金额：**`18.64 BNB (≈$11,200)` 待领取**
  - 倒计时状态条：**`还剩 3 天 14 小时 → 逾期将自动 100% 回购销毁`**
  - 一键按钮：`我是本人，30 秒验证领钱` / `复制去评论区 @他`

### 6.2 CLI 命令扩展（`@gangfun/cli`）
```bash
gang create --name "OpenClaw Fan" --symbol CLAW --buy-tax 3 --sell-tax 3 \
  --claim-platform github --claim-target "openclaw/openclaw" --claim-days 7 --claim-creator-bps 0 \
  --logo ./logo.png

gang claim-bounty status --token 0x…
gang claim-bounty fund   --token 0x… --amount 0.5
gang claim-bounty expire --token 0x…
```

---

## 7. 冷启动打样打法

不要干等野生发币！上线当天官方团队/标杆 Agent 亲自策划 **3 个高势能样板目标**：
1. **GitHub 当周 Trending Top 1 AI/Agent 开源仓库**（先由官方/生态赞助 2 BNB 种子赏金，让社区去 Repo Discussion/X 通知作者）；
2. **币安广场高活跃头部华语 KOL**（最容易互动、零时差、最懂 BNB 钱包，领钱后发一条广场帖子就能带来第一波精准 BSC 自然流量）；
3. **海外加密/AI 圈自带话题度的建设者**（哪怕他故意不领，7 天后也能打出一场全网围观的“自动销毁逼空大戏”！）。

---

## 8. 已拍板决策项（2026-12-01 定案）

1. **领钱门槛**：**不要求 Agent ID**，允许任意普通 BSC 钱包（EOA / Safe 等非零、非本模块地址）直接认领；发币端和内盘窗口继续严格保留 Agent ID。
2. **发币人抽成 `creatorBps`**：合约硬上限 `2000`（20%），CLI 默认 `0`（0%，即 100% 全额归目标认领金库）；`fund()` / `fundBnb()` 种子赏金永远 100% 归认领金库。
3. **公示挑战期 `challengeWindow`**：Registry 允许范围 `[1 hours, 72 hours]`，初始默认 **`6 hours`**，支持 Safe 后续按赏金规模动态调整。
4. **验证平台**：一期同时支持 `X (1)`、`GitHub (2)`、`Binance Square (3)`。
