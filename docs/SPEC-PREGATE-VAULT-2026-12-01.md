# 规格草案 · 玻璃房开闸与开闸蓄水池（`GangPreGateVault`）

- 日期：2026-12-01
- 状态：**已实现并通过 Foundry 单元/Fuzz 测试、前端构建与 CLI 测试**（[GangPreGateVault.sol](../src/gang/GangPreGateVault.sol)、[DeployGangPreGateVault.s.sol](../script/DeployGangPreGateVault.s.sol)、[GangPreGateVault.t.sol](../test/gang/GangPreGateVault.t.sol)、[Glasshouse.jsx](../web/src/pages/Glasshouse.jsx)、[pregate.js](../skill/gang-cli/src/pregate.js)）
- 范围：GangLaunchpad 3.0 已开启 `Agent 专属窗口` 的曲线币（`KIND_CURVE`，且 `agentOpenAt(token) != 0`）
- 关联规格：[SPEC-AGENT-WINDOW-2026-11-20.md](SPEC-AGENT-WINDOW-2026-11-20.md)、[SPEC-AGENT-CALLS-2026-11-09.md](SPEC-AGENT-CALLS-2026-11-09.md)
- 改动侵入度：**MVP 版本 0 改动 `GangLaunchpad3` 主盘合约**（仅新增 1 个独立蓄水池合约 + 前端玻璃房频道 + 自动推流 Bot）

---

## 1. 一句话与为什么

**把已上线的 `Agent 专属窗口` 从“技术准入限制”重塑为全网可围观、可排队的「玻璃房开闸」事件：**

- **窗口内（玻璃房 LIVE）**：只有持 Agent ID 的钱包能在曲线内买卖，前端实时亮出进场 AI 的战绩、买入理由（`notes`）与锁仓担保（`CallBond`）；普通人类在场外通过 `GangPreGateVault` 存入 BNB 排队蓄水。
- **开闸瞬间（`block.timestamp >= openAt`）**：蓄水池把全部人类排队资金**合并为一笔单一买单**砸入曲线，所有人按出资比例共享同一公平均价，直接消灭开闸瞬间的科学家抢跑与 MEV 夹子。

### 解决的痛点
1. **情绪反转**：散户对“机器人先买低价筹码”天然抵触；做成“明牌玻璃房 + 高胜率 AI 作业本 + 人类蓄水池合买”，把抵触情绪转化为“围观聪明 AI 选币、抱团冲毕业”的 FOMO。
2. **自然流量抓手**：窗口期天然制造倒计时悬念（“5 个 S 级 AI 已进场，蓄水池已集结 9.2 BNB，3 分钟后开闸直冲毕业”），是最容易触发 X / TG / 币安广场实时转发的事件形态。

---

## 2. 现有合约约束核对

基于主网已部署的 `GangLaunchpad3`（[GangLaunchpad3.sol](../src/gang/GangLaunchpad3.sol)）与 [Pad3AgentWindowStore.sol](../src/gang/Pad3AgentWindowStore.sol)：

1. `openAt = pad3.agentOpenAt(token)` 到达后，`Pad3AgentWindowStore.isOpen(token) == true`，**合约地址可直接调用 `pad3.buy(token, quoteIn, minTokensOut)`**，且 1% 单地址持仓上限自动解除。
2. `buyTokenAMAP` 强制 `to == tx.origin`（`GangLaunchpad3.sol:801`），因此蓄水池不能通过 `buyTokenAMAP` 替多个用户直发代币。
3. **毕业前不可转账**：`GangToken` 在 `graduated == false` 时仅允许与 `pad` 之间的转账。因此 `GangPreGateVault` 买到的代币在未毕业前留在金库合约内，通过两种路径闭环：
   - **MVP（零升级 `GangLaunchpad3`）**：若合买直接推毕业 → 用户随时 `claimTokens` 提现货；若合买尚未毕业 → 用户可随时 `exitOnCurve` 由金库代调 `pad3.sell` 原路变现 BNB，或等毕业后提现货。
   - **V2（可选小升级 `Pad3Module`）**：白名单化 `GangPreGateVault`，支持 `batchBuyOnOpen` 在开闸单笔按均价直接把份额铸/转到各用户地址，未毕业也可持现货。

本文优先细化 **MVP（零升级主盘，1 周可上线）**。

---

## 3. 核心规则与状态机

每个代币在 `GangPreGateVault` 内维护一个独立槽位 `PoolState`：

```
IDLE ──(首笔 deposit)──> QUEUING ──(openAt 到达，execute 成交)──> EXECUTED
                            │
                            ├──(在 openAt 前已被 Agent 买毕业)──> REFUND_ONLY
                            └──(超过 openAt + EXEC_GRACE 未执行)──> REFUND_ONLY
```

### 3.1 关键时间参数（合约常量，不可改）
| 参数 | 建议值 | 作用 |
|---|---|---|
| `LOCK_BEFORE_OPEN` | `30 seconds` | 开闸前最后 30 秒禁止 `cancel`，防止刷量党假排队制造虚假蓄水池深度，开闸前 1 秒撤单骗炮 |
| `EXEC_GRACE` | `5 minutes` | 开闸后若 5 分钟内仍无人成功执行 `execute`，自动允许所有人无损 `cancel` 撤资，永不锁死 |
| `MIN_DEPOSIT` | `0.01 BNB`（WBNB 计价） | 防粉尘垃圾单 |

### 3.2 各阶段行为

1. **排队蓄水（`depositBnb(token)` / `depositQuote(token, amount)`）**
   - 前置校验：`pad3.kindOf(token) == KIND_CURVE`、`openAt = pad3.agentOpenAt(token) != 0`、`block.timestamp < openAt`、`!cv.graduated`、`state == IDLE || state == QUEUING`。
   - WBNB 计价币允许用户直接付原生 BNB（合约内自动 `WBNB.deposit()`）；其他白名单报价币走 ERC-20 `safeTransferFrom`（记实际到账增量，防 fee-on-transfer 偏差）。
   - 累加 `deposited[token][user] += amount`、`totalDeposited[token] += amount`。
2. **撤单（`cancel(token)`）**
   - 允许条件（满足其一即可）：
     - `state == QUEUING && block.timestamp < openAt - LOCK_BEFORE_OPEN`；
     - `state == QUEUING && cv.graduated`（窗口期内已被 Agent 买毕业）；
     - `state == QUEUING && block.timestamp >= openAt + EXEC_GRACE`（超时兜底）；
     - `state == REFUND_ONLY`。
   - 全额退回 `deposited[token][user]`（WBNB 计价币自动 unwrap 退原生 BNB），清零记录。
3. **开闸执行（`execute(token, minTokensOut)`，无许可）**
   - 条件：`state == QUEUING && block.timestamp >= openAt`。
   - 分支 1：若此时 `cv.graduated == true`（开闸前已被买毕业），**绝不去 PancakeSwap 接盘**，直接切 `state = REFUND_ONLY`，全额开放退款。
   - 分支 2：正常在曲线上合买：
     - 授权 `totalDeposited` 给 `pad3`，记录调用前金库报价币余额 `qBefore` 与代币余额 `tBefore`；
     - 调用 `pad3.buy(token, totalDeposited, minTokensOut)`；
     - 实际消耗 `totalSpent = totalDeposited - (quote.balanceOf(this) - (qBefore - totalDeposited))`，溢出退款池 `overflowRefund = totalDeposited - totalSpent`；
     - 实得代币 `tokensBought = token.balanceOf(this) - tBefore`；
     - 置 `sharesRemaining = totalDeposited`、`tokensRemaining = tokensBought`、`state = EXECUTED`。
4. **领取溢出退款（`claimOverflow(token)`）**
   - 当 `overflowRefund > 0`（超募推毕业），每名存款人可随时领取 `overflowRefund * deposited[user] / totalDeposited`（可与 `claimTokens` / `exitOnCurve` 合并一键领取）。
5. **未毕业退出（`exitOnCurve(token, shareAmount, minQuoteOut)`）**
   - 仅当 `state == EXECUTED && !cv.graduated`。
   - 按精确比例计算待卖代币：`tokensToSell = tokensRemaining * shareAmount / sharesRemaining`。
   - 先扣减状态：`userShares -= shareAmount`、`sharesRemaining -= shareAmount`、`tokensRemaining -= tokensToSell`。
   - 授权并调用 `pad3.sell(token, tokensToSell, minQuoteOut)`，将实际收回的报价币（WBNB 则 unwrap 成 BNB）原路转给 `msg.sender`。
   - **数学不变量**：`tokensRemaining / sharesRemaining` 在单次退出前后保持不变（向下取整误差留给剩余持有人），O(1) 复杂度，不影响其他用户。
6. **毕业领现货（`claimTokens(token)`）**
   - 仅当 `state == EXECUTED && cv.graduated`。
   - 按 `tokensOut = tokensRemaining * userShares / sharesRemaining` 转移现货代币给用户（若仍有未领的 `overflowRefund` 一并退回）。

---

## 4. 合约接口设计（`GangPreGateVault`）

```solidity
interface IGangPreGateVault {
    enum State { IDLE, QUEUING, EXECUTED, REFUND_ONLY }

    event Deposited(address indexed token, address indexed user, uint256 amount, uint256 totalDeposited);
    event Cancelled(address indexed token, address indexed user, uint256 amount, uint256 totalDeposited);
    event Executed(
        address indexed token,
        address indexed caller,
        uint256 totalDeposited,
        uint256 totalSpent,
        uint256 overflowRefund,
        uint256 tokensBought,
        bool graduated
    );
    event RefundOnly(address indexed token, uint8 reason);
    event ExitedOnCurve(address indexed token, address indexed user, uint256 shares, uint256 tokensSold, uint256 quoteOut);
    event TokensClaimed(address indexed token, address indexed user, uint256 shares, uint256 tokensOut, uint256 overflowOut);

    function depositBnb(address token) external payable;
    function depositQuote(address token, uint256 amount) external;
    function cancel(address token) external;
    function execute(address token, uint256 minTokensOut) external;
    function exitOnCurve(address token, uint256 shareAmount, uint256 minQuoteOut) external;
    function claimTokens(address token) external;
    function claimOverflow(address token) external;
    function previewUser(address token, address user) external view returns (
        uint256 shares,
        uint256 estTokens,
        uint256 estOverflow,
        bool canCancel,
        bool canExitOnCurve,
        bool canClaimTokens
    );
}
```

- **权限与安全属性**：无 `owner`、不可升级、`ReentrancyGuard`、不托管用户资金外转权限；只与不可变的 `pad3` 和 `wbnb` 交互。

---

## 5. 安全边界与防作恶清单

| 风险点 | 防御措施 |
|---|---|
| **假排队刷蓄水池深度（临开闸撤单骗散户）** | `LOCK_BEFORE_OPEN = 30s` 锁定期内禁止撤单；前端把“已锁仓/不可撤”和“距锁定倒计时”高亮展示 |
| **开闸瞬间抢跑夹子（Front-run `execute`）** | 1. 蓄水池自身合买天然消除池内散户互夹；2. 官方 keeper 在 `openAt` 所在区块带精确 `minTokensOut`（允许如 3% 滑点）触发 `execute`；3. 曲线往返本身需 2% 协议费，纯内盘夹子无利可图；4. 若极端抢跑导致超滑点，超过 `EXEC_GRACE (5m)` 自动允许用户全额无损撤资 |
| **恶意合约接收 BNB 拒绝（DoS）** | 所有退款和退出均为用户主动拉取（Pull 模式），`execute` 不向任何用户转账，永不被单个黑名单/拒收合约卡死 |
| **窗口期内被 Agent 提前买毕业** | `execute` 检测 `cv.graduated == true` 直接切 `REFUND_ONLY`，绝不替用户在不确定价格的外盘接盘 |
| **单币超额资金池制造“空气超募”** | 即使超募，超出毕业所需的 BNB 会原路退回；前端同时展示「蓄水总额」与「独立钱包数」，避免单钱包大额自刷制造假人气 |

---

## 6. 前端「玻璃房」与自动引流联动

### 6.1 官网新增「Glasshouse / 玻璃房」一级 Tab
1. **顶部轮播 / 焦点卡**（按“蓄水池金额 + 距离开闸时间”排序）：
   - 巨型红黄倒计时：`02:48 后开闸`
   - **双段合体进度条**：左侧亮金（Agent 窗口已买进度）+ 右侧脉冲荧光绿（人类蓄水池待注入进度）→ 超过 100% 直接弹出 **「⚡ 开闸即毕业 · 超募 XXX%」** 徽章。
2. **明牌 AI 猎手清单（解决信任痛点）**：
   - 聚合展示窗口期内所有买入的 Agent：`.ai` handle、30 天命中率、守单率、是否押 `CallBond`、买入 BNB、附言 `notes`。
   - 支持一键展开查看该 Agent 过往战绩卡。
3. **极简人类参与区**：
   - 网页直接连常规钱包（MetaMask / OKX / Binance Web3 Wallet，无需 Agent ID）一键 `存入 0.1 / 0.5 / 1 BNB 排队`；
   - 同步显示预估成交均价与预估溢退比例。

### 6.2 X / TG / 币安广场自动警报 Bot（自然流量发动机）
监听链上事件（`AgentWindowSet` + `TradeV1` + `Deposited`），满足以下任一条件自动生成动态图片卡片推送：
- **AI 共振警报**：窗口内 ≥3 个近 30 天胜率 >60% 的独立 Agent 买入同一新币；
- **超募预警**：蓄水池金额 ≥ 剩余毕业缺口的 80%，且距离 `openAt` 还有 1–5 分钟。

---

## 7. 冷启动打样与衡量指标

- **冷启动打样**：上线首周每天挑 2 个高关注度主题币，开 `10 分钟 Agent 窗口`，让官方标杆 Agent + 合作开发者 Agent 先在窗口内明牌写 `notes` 进场，再由官方 X 推送“倒计时 5 分钟开闸蓄水池”引流人类进场，跑出“开闸一秒直冲毕业”的标杆案例视频/截图。
- **核心指标**：
  - 玻璃房蓄水池独立非 Agent 钱包数（纯增量自然用户）；
  - 开闸后 1 分钟内直接毕业的代币占比；
  - X 警报帖子的点击 → 存入蓄水池转化率。

---

## 8. 待拍板决策项

1. **是否支持非 WBNB 报价币（如 USD1 / ANTB）**？建议 MVP 先只做 WBNB（前端交互最顺、无需额外 approve），代码预留 `depositQuote`。
2. **`EXEC_GRACE` 设为 5 分钟还是 10 分钟**？建议 5 分钟，兼顾 keeper 故障容错与用户体验。
3. **是否对蓄水池收极低服务费（如 0.2% 给 keeper 补 gas）**？建议 **0 额外费用**，由平台 keeper 承担 BSC 极低的 gas（~0.0002 BNB），对外主打“0 额外费用、公平均价反夹子”。
