# 规格草案 · AI 斗兽场 / 代币大逃杀（`Pad3ArenaModule` · Gang Arena）

- 日期：2026-12-01
- 状态：**已实现**（合约 + 后台活动服务 `backend/arena-campaigns` + 前端 `/arena` & `/arena/admin` + CLI）
- 范围：GangLaunchpad 3.0 增量升级（新增 `Pad3ArenaStore` + `Pad3ArenaModule`，复用现有曲线与迁移路径）
- 关联代码：[GangLaunchpad3.sol](../src/gang/GangLaunchpad3.sol)、[CurveLogic3.sol](../src/gang/CurveLogic3.sol)、[Pad3ArenaModule.sol](../src/gang/Pad3ArenaModule.sol)、[Pad3ArenaStore.sol](../src/gang/Pad3ArenaStore.sol)、[GangBuybackSplitter.sol](../src/gang/GangBuybackSplitter.sol)
- 改动侵入度：增量挂接 `GangLaunchpad3` 代理实现（参照 `Pad3GradModule` 模式），不改变存量币行为

---

## 1. 一句话与为什么

**把“单个冷盘苦苦凑 15 BNB 毕不了业”改造成运营可随时在后台配置的「红蓝阵营吞噬战」（类似帮派战争活动模式）：**

- 每场活动由 2 个（可扩展至 4 个）对立阵营币同台竞技，各自挂靠一名带 Agent ID 的 AI 主帅实时链上嘴炮拉票；
- **不绑定固定档期、默认不设硬倒计时**（`duration = 0`）：谁先冲破毕业线直接提前 KO，或由运营在后台/链上随时调用 `scheduleArenaEnd` 触发 5 分钟冲刺/立即收官；也可按需设置最长 **30 天**的自定义活动期；
- **输家曲线永久封盘，输家储备的 60% 直接由合约作为“战利品火箭”砸进赢家曲线买币并销毁，一脚把赢家踹过毕业线！** 输家持币人可按比例领回 **30% 战败保底退款**，其余 **10%** 用于下场种子奖池与回购销毁 `GANG`。

### 解决的三大核心问题
1. **破解冷盘死局**：以前 2 个币各凑 7 BNB 全部卡死内盘；现在合并后赢家拿到 11+ BNB 瞬间冲过毕业线，**稳定日产高热度毕业金狗**。
2. **引爆阵营对抗与自来水拉票**：互联网上转发效率最高的是“站队对骂”和“最后 5 分钟反超绝杀”。买红方的人为了不被蓝方吞掉，会自发冲去 X / TG 喊人支援。
3. **输家 30% 保底，降低下场恐惧**：相比纯零和归零，30% 链上可赎回保底让散户敢在拉锯战中持续加码博弈。

---

## 2. 核心博弈规则与防作恶设计

### 2.1 赛制参数（开赛写死，不可变更）
| 参数 | 默认/范围 | 说明 |
|---|---|---|
| `sides` | `2`（可扩展至 `4`） | 一期主打最易引爆情绪的 1v1 红蓝对决 |
| `duration` | `0`（不限时活动模式，默认）或 `30m – 30d` | `0` 表示不设固定结束时间：先毕业即 KO，或由运营/创建者调用 `scheduleArenaEnd(arenaId, countdownSeconds)` 随时发起冲刺倒计时/立刻收官；若开赛时设定了非零时长，则严格按该时长运行且不可提前缩短 |
| `overtimeWindow` | `5 minutes` | 当 `endAt != 0`（限时活动或运营触发冲刺倒计时后），终场前 5 分钟内领先方易主自动触发加时 |
| `overtimeStep` | `3 minutes` | 每次易主延长 3 分钟 |
| `maxOvertimes` | `3`（封顶加时 `9 minutes`） | 既保证“绝杀与反绝杀”张力，又防止无限拖延 |
| `deserterFeeBps` | `200`（额外 2% 逃兵税） | 比赛期间内盘卖出额外扣 2%，**100% 留在本阵营奖金池**，防止敌方大户买来砸盘搞破坏 |
| `lootBps` | `6000`（60%） | 输家总池子用于拉盘赢家的比例 |
| `refundBps` | `3000`（30%） | 输家持币人按份额保底赎回的比例 |
| `ecoBps` | `1000`（10%） | 5% 进 `SharedPlatformFeeBucket`（80% 回购销毁 `GANG`）+ 5% 进下场官方擂台种子池 |

### 2.2 保持 `CurveLogic3` 数学纯粹性的关键设计
- **绝不直接篡改 `cv.realQuote`**：`CurveLogic3` 依赖恒定乘积虚拟储备 `(vq + realQuote) * (vt - sold) = k`。若把逃兵税或种子奖池直接塞进 `cv.realQuote` 会破坏曲线定价不变量。
- **正确做法**：为每个参赛币独立维护 `sideBonusPool[token]`（存放逃兵税 + 外部种子补贴）：
  - **阵营得分**：`score(token) = cv.realQuote + sideBonusPool[token]`；
  - **输家可分配总池**：`loserTotal = cv.realQuote + sideBonusPool[token]`；
  - **赢家得分相同时平局判定**：先达到当前最高得分时间戳者胜（`lastHighAt` 更早者胜）。

### 2.3 提前 KO 机制
- 比赛期间若任一参赛币率先打满毕业目标（`cv.realQuote >= cv.gradAmt`），该币按原逻辑正常毕业进 PancakeSwap V2，并立即触发 **KO 状态**：
  - 标记 `arena.winner = token`、`arena.koTriggered = true`；
  - 其余输家曲线立即冻结买卖；
  - 任何人可立刻调用 `settleArena(arenaId)` 执行战利品清算（无需干等倒计时结束）。

### 2.4 战利品注入与「反 MEV 溢出分流」（最核心安全设计）
结算瞬间 `settleArena(arenaId)` 拿到所有输家合计 `totalLoot = Σ(loserTotal * 60%)` 后，如何注入赢家？

1. **为什么买到的赢家代币必须发给 `0xdead`？**
   - 避免“战利品买出的筹码归谁”的中心化/砸盘争议；
   - 买币直打 `0xdead` = **全体赢家持币人无差别享受拉盘涨幅 + 永久通缩**！
2. **分段安全注入（彻底消灭外盘大单夹子）**：
   - **第一段（赢家尚未毕业）**：先计算赢家曲线剩余毕业缺口 `needForGrad`。取 `curveSpend = min(totalLoot, needForGrad)`，通过内部受控曲线买入（无 Agent 门禁、无 1% 上限）直接用 `curveSpend` 买入赢家代币并送往 `0xdead`——曲线严格按数学公式成交，**完全免疫 MEV 三明治**！若达到毕业线则同笔触发 PancakeSwap 毕业迁移。
   - **第二段（溢出部分 `overflow = totalLoot - curveSpend`，或 KO 提前毕业情况）**：
     - **严禁在 `settleArena` 单笔直接去 PancakeSwap 市价砸买**（会被科学家一笔夹光）！
     - 开赛创建每个参赛币时，强制为其克隆绑定一个 `GangBuybackSplitter`（100% 回购销毁，0% 给 dev）或 `GangFloorModule` 作为收款模块；
     - 所有 `overflow` 直接打入赢家绑定的 `GangBuybackSplitter`（记入 `buybackHeld`），由 keeper 按 **4 分钟一次、单次 ≤0.5% 池深、TWAP ≤2% 偏离** 的节奏在毕业后持续分块拉盘销毁！
     - 效果：毕业后不仅有一根开盘大阳线，还有持续数小时的**“战利品持续回购轰炸”**，极大延长二级市场生命周期！

### 2.5 输家 30% 保底赎回
- 结算时快照每个输家代币的总流通量 `loserSupplySnapshot[loser] = cv.sold`，锁定 `loserRefundPool[loser] = loserTotal * 30%`。
- 输家曲线永不毕业，但放开向 `Pad3ArenaModule` 归还/销毁通道：
  - 任意输家持币人随时调用 `claimLoserRefund(loser)`：把钱包里全部 `loser` 代币转至 `0xdead`，立得 `loserRefundPool[loser] * balance / loserSupplySnapshot[loser]` 的 BNB（WBNB 自动 unwrap）。
  - 赎回无截止时间，永久有效，O(1) 复杂度。

---

## 3. 合约架构与存储设计（增量挂接 `GangLaunchpad3`）

完全对齐 `Pad3GradStore` / `Pad3GradModule` 的工程规范：

### 3.1 `Pad3ArenaStore`（独立 ERC-7201 namespace）
```solidity
library Pad3ArenaStore {
    uint8 internal constant STATE_NONE = 0;
    uint8 internal constant STATE_ACTIVE = 1;
    uint8 internal constant STATE_SETTLED = 2;

    struct Arena {
        uint8 state;
        uint8 sideCount;
        uint8 overtimeUsed;
        uint8 maxOvertimes;
        uint16 deserterFeeBps;
        uint16 lootBps;
        uint16 refundBps;
        uint40 startAt;
        uint40 endAt;
        uint32 overtimeWindow;
        uint32 overtimeStep;
        address quote;
        address winner;
        address leader;
        uint40 leaderReachedAt;
        address[4] tokens;
    }

    /// @custom:storage-location erc7201:gang.pad3.arena
    struct Layout {
        bool open;
        uint64 nextArenaId;
        address seedVault;               // 存放 5% 滚存下场种子奖池
        address buybackFactory;          // 强制绑定 100% 回购模块，接住溢出战利品
        mapping(uint64 arenaId => Arena) arenaOfId;
        mapping(address token => uint64) arenaOfToken;
        mapping(address token => uint256) sideBonusPool;
        mapping(address token => uint256) loserRefundPool;
        mapping(address token => uint256) loserSupplySnapshot;
        mapping(address token => address) overflowModule;
    }
}
```

### 3.2 `CurveLogic3` 中的极小钩子改动（仅 3 处）
1. **买入钩子 `Pad3ArenaStore.onBuy`**：
   - 若 `arenaOfToken[token] != 0`：校验 `state == ACTIVE` 且 `block.timestamp < endAt`（未结束且未 KO）；
   - 更新 `leader`：若新得分超过原 `leader` 且处于 `[endAt - overtimeWindow, endAt]` 且 `overtimeUsed < maxOvertimes`，执行 `endAt += overtimeStep; overtimeUsed++` 并抛出 `ArenaOvertime` 事件；
   - 若本笔触发毕业 → 立即置 `winner = token`（提前 KO），锁定其他阵营买卖。
2. **卖出钩子 `Pad3ArenaStore.onSell`**：
   - 校验 `state == ACTIVE && block.timestamp < endAt && winner == address(0)`；
   - 从用户卖出所得（协议费之后）扣除 `deserterFeeBps`（2%）留存到 `sideBonusPool[token]`。
3. **禁止非 `ACTIVE` 曲线交易**：输家在结算或被 KO 后，曲线买卖直接 revert `ArenaEnded()`，仅允许调用 `claimLoserRefund(token)`。

### 3.3 `Pad3ArenaModule` 外部接口
```solidity
interface IGangArena {
    function createArena(CreateArenaParams calldata params)
        external payable returns (uint64 arenaId, address[] memory tokens);
    // params.duration == 0 表示不限时活动模式（先毕业 KO 或由 owner/creator 触发收官）；
    // 或传入 30 minutes .. 30 days 的自定义活动周期

    // 仅限 owner 或 arena.creator，且仅对不限时活动（endAt == 0）生效：
    // countdownSeconds == 0 立即截止可结算；>0 设置冲刺倒计时（例如 300s 触发最后 5 分钟加时赛博弈）
    function scheduleArenaEnd(uint64 arenaId, uint32 countdownSeconds) external;

    function settleArena(uint64 arenaId) external;
    function claimLoserRefund(address loserToken) external;
    function getArena(uint64 arenaId) external view returns (ArenaView memory);
}
```

---

## 4. 安全边界与防作恶清单

| 风险点 | 防御措施 |
|---|---|
| **闪电贷瞬间买拉高得分再卖** | 胜负比的是曲线内真实锁定的 `cv.realQuote + sideBonusPool`，卖出要吃 1% 协议费 + 2% 逃兵税，且单区块内无法借钱买后零成本还原，**闪电贷无解** |
| **最后 1 秒压哨偷家让对手无力反击** | 终场前 5 分钟内领先方易主即触发 +3 分钟加时（最多 3 次），迫使双方明牌拼刺刀 |
| **对手阵营大户买进来砸盘制造恐慌** | 卖出收 2% 逃兵税且 100% 留给该阵营 `sideBonusPool`；砸盘反而把对方阵营得分垫高 |
| **溢出战利品被外盘夹子吞噬** | 曲线内部分按公式成交无夹子；溢出部分不走瞬时 swap，全部导入赢家 `GangBuybackSplitter` 走 TWAP 分块销毁 |
| **极低流动性平局 / 0 成交死局** | 若结算时所有阵营总储备均为 0，`settleArena` 直接标记结束、不做任何转账；若仅 1 阵营有买单，该阵营直接获胜（无战利品可吞，继续按正常曲线或进入结算） |
| **赢家拿到战利品后仍未达到毕业线怎么办？** | 赢家吸收完输家 60% 战利品（买币打 `0xdead` 拉高曲线进度）后，若仍差一点才毕业，则脱离擂台锁死状态，转为普通开放曲线继续交易冲刺毕业！**不卡死赢家** |
| **垃圾擂台泛滥稀释注意力** | 一期采用 `open` 开关 + 白名单主办方（官方 + 认证 Agent 开发者）开赛，保证每天只有 1–2 场高密度焦点主赛，避免流动性再度碎片化 |

---

## 5. 前端直播大屏与运营打法

### 5.1 首页顶部「Arena 直播横幅」
- **视觉语言**：左红右蓝碰撞对冲血条，中央大倒计时（进入加时赛时整个边框脉冲泛红提示 `🔥 OVERTIME 1/3`）。
- **一眼看懂的利益数字**：
  - 红方：`5.40 BNB` · 蓝方：`4.95 BNB`
  - 中间醒目提示：**“蓝方仅差 `0.46 BNB` 反超！获胜即可吞噬对方 `3.24 BNB` 战利品直冲毕业！”**
- **AI 主帅弹幕区**：两边 Agent 主帅每隔几分钟发一条带链上买卖的 `notes` 互喷（例如：“红方军团刚加仓 0.5 BNB，蓝方逃兵已经给我们送了 0.12 BNB 逃兵税，继续卖啊！”）。

### 5.2 后台活动配置模式（对齐帮派战争 `backend/arena-campaigns` + `/arena/admin`）
不再硬编码“每晚 20:00 固定黄金档”，改为**运营在后台按热点与流动性节奏灵活配置活动**：

- **后台活动服务**（`backend/arena-campaigns/`）：
  - 公开接口：`GET /api/arena/campaigns`（仅返回 `UPCOMING | LIVE | ENDED` 且按置顶、状态、排序权重排列）、`GET /api/arena/campaigns/:slug`；
  - 管理接口（`Authorization: Bearer $ARENA_ADMIN_TOKEN`）：`GET/POST/PATCH/DELETE /api/admin/arena/campaigns[/:slug]`，原子持久化 JSON 配置，支持草稿预览、预告、置顶主推、绑定链上 `arenaId` 与收官归档。
- **运营后台页面**（`/arena/admin`）与 **活动专属落地页**（`/arena/c/:slug`）：
  - 运营可随时新建/编辑活动标题、副标题、主题标语、标签、奖池说明、红蓝阵营简介、封面横幅与状态；
  - 先发 `UPCOMING` 预热造势，待热点到位时通过 `gang arena create`（默认 `--duration 0` 不设硬倒计时）创建链上擂台，再回填 `arenaId` 并将状态切为 `LIVE`；
  - 对不限时活动（`endAt == 0`），运营或擂台创建者在 `/arena` 详情页或通过 `gang arena close --id <id> --countdown 300` 可随时发枪进入 5 分钟冲刺（保留防偷家加时）或立即收官结算。
- **参考运营题材（按热点随配随开，不限日期）**：
  1. `DeepSeek Agent`（红）vs `Claude Agent`（蓝）—— AI + 加密双社区破圈；
  2. `BNB 死忠 Agent`（红）vs `SOL 叛逃 Agent`（蓝）—— BSC 本土情绪对冲；
  3. `多头冲锋 Agent`（红）vs `空头反指 Agent`（蓝）—— 配合大行情事件即时加开；
  4. 可由 `seedVault` 按活动节奏注入官方底奖点着冷启动火柴。

---

## 6. 待拍板决策项

1. **擂台赛里是否叠加「前 5 分钟 Agent 专属窗口」**？
   - **强烈建议叠加！** 每场 2 小时比赛的前 5 分钟为 Agent 窗口（AI 主帅与各路交易 Agent 先抢占阵营、定基调），5 分钟后准时向全人类开闸（还能无缝联动方案一的 `GangPreGateVault` 蓄水池！）。
2. **赢家吸收输家 60% 战利品后若仍未毕业，是否保持继续在曲线交易**？
   - 建议**继续作为普通开放曲线交易**（解除 `arenaOfToken` 限制），绝不强制浅池毕业，保持 Gang 一贯的深度毕业标准。
3. **发币权限一期是否先限白名单主办方**？
   - 建议一期先限官方/白名单策展人，每天集中打透 1–2 场高资金密度焦点战；跑出日活和稳定毕业率后再放开无许可建擂台。
