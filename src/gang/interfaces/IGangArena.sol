// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title IGangArena — GangLaunchpad 3.0's AI Arena / Token Battle Royale (Pad3ArenaModule)
/// @notice 2–4 competing curve tokens battle either in open-ended campaign mode (`duration == 0`, ending on first
///         graduation KO or when ops/creator calls `scheduleArenaEnd`) or over a flexible timed window up to 30 days
///         (with anti-snipe overtime on late lead changes and a 2% deserter sell fee that stays in each side's bonus
///         pool). At KO or countdown expiry, `settleArena` locks losers permanently, injects 60% of losers' quote (+
///         winner's bonus pool) into the winner via curve buy-and-burn to `0xdead` (with overflow routed to the winner's
///         100% buyback-burn splitter so outer-pool buys are TWAP-chunked and MEV-safe), locks 30% for permanent pro-rata
///         loser refunds, and sends 10% to ecosystem buyback + next-arena seed vault.
interface IGangArena {
    struct ArenaSideInput {
        string name;
        string symbol;
        string logoURI;
        string metaURI;
        address captain;
        address overflowModule;
    }

    struct ArenaParams {
        address quote;
        address refPool;
        uint256 gradBnb;
        uint32 duration;
        uint32 overtimeWindow;
        uint32 overtimeStep;
        uint8 maxOvertimes;
        uint16 deserterFeeBps;
        uint16 agentWindowMinutes;
        uint16 buyTaxBps;
        uint16 sellTaxBps;
        uint256 seedAmount;
    }

    struct ArenaView {
        uint64 id;
        uint8 state;
        uint8 sideCount;
        uint8 overtimeUsed;
        uint8 maxOvertimes;
        bool koTriggered;
        uint16 deserterFeeBps;
        uint16 lootBps;
        uint16 refundBps;
        uint40 startAt;
        uint40 endAt;
        uint32 overtimeWindow;
        uint32 overtimeStep;
        address creator;
        address quote;
        address winner;
        address leader;
        uint40 leaderReachedAt;
    }

    struct SideView {
        address token;
        address captain;
        address overflowModule;
        uint256 realQuote;
        uint256 bonusPool;
        uint256 score;
        uint256 gradAmt;
        bool graduated;
        uint256 loserRefundPool;
        uint256 loserRefundRemaining;
        uint256 loserSupplySnapshot;
    }

    event ArenaOpenSet(bool open, bool permissionless);
    event ArenaCuratorSet(address indexed curator, bool allowed);
    event ArenaDepsSet(address indexed seedVault, address indexed handlerAdmin, address indexed buybackFactory);
    event ArenaCreated(
        uint64 indexed arenaId,
        address indexed creator,
        address indexed quote,
        uint40 startAt,
        uint40 endAt,
        uint16 deserterFeeBps,
        uint256 seedAmount,
        address[] tokens
    );
    event ArenaLeaderChanged(uint64 indexed arenaId, address indexed leader, uint256 score);
    event ArenaOvertime(uint64 indexed arenaId, address indexed challenger, uint8 overtimeUsed, uint40 newEndAt);
    event ArenaEndScheduled(uint64 indexed arenaId, address indexed caller, uint40 endAt);
    event ArenaKO(uint64 indexed arenaId, address indexed winner, uint256 score);
    event DeserterFeeAccrued(uint64 indexed arenaId, address indexed token, uint256 fee, uint256 bonusPool);
    event ArenaSettled(
        uint64 indexed arenaId,
        address indexed winner,
        uint256 totalLoot,
        uint256 curveSpent,
        uint256 overflowToBuyback,
        uint256 totalRefund,
        uint256 totalEco
    );
    event LoserRefundClaimed(
        uint64 indexed arenaId, address indexed loserToken, address indexed user, uint256 tokensBurned, uint256 quoteOut
    );

    error ArenaClosed();
    error NotArenaCurator();
    error BadArenaParams();
    error BadOverflowModule();
    error ArenaNotFound();
    error ArenaNotSettleable();
    error ArenaEnded();
    error NotSettledLoser();
    error NothingToClaim();

    function setArenaOpen(bool open, bool permissionless) external;
    function setArenaCurator(address curator, bool allowed) external;
    function setArenaDeps(address seedVault, address handlerAdmin, address buybackFactory) external;

    function createArena(ArenaSideInput[] calldata sides, ArenaParams calldata params)
        external
        payable
        returns (uint64 arenaId, address[] memory tokens);

    function scheduleArenaEnd(uint64 arenaId, uint32 countdownSeconds) external;
    function settleArena(uint64 arenaId) external;
    function claimLoserRefund(address loserToken) external returns (uint256 payout);

    function getArena(uint64 arenaId) external view returns (ArenaView memory);
    function getArenaSides(uint64 arenaId) external view returns (SideView[] memory);
    function arenaOfToken(address token) external view returns (uint64);
    function arenaCount() external view returns (uint64);
    function arenaConfig()
        external
        view
        returns (bool open, bool permissionless, address seedVault, address handlerAdmin, address buybackFactory);
    function isArenaCurator(address who) external view returns (bool);
    function previewLoserRefund(address loserToken, address user)
        external
        view
        returns (uint256 tokenBalance, uint256 refundAmount);
    function canSettleArena(uint64 arenaId) external view returns (bool);
}
