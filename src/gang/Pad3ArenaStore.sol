// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IGangLaunchpad} from "./interfaces/IGangLaunchpad.sol";
import {IGangArena} from "./interfaces/IGangArena.sol";

/// @title Pad3ArenaStore — GangLaunchpad 3.0's AI Arena state in its own ERC-7201 namespace, plus the curve hooks
///        run by CurveLogic3 (docs/SPEC-ARENA-BATTLE-2026-12-01.md)
/// @notice Each hook skips non-arena tokens after reading `arenaOfToken[token]`.
///         UPGRADES: append members only at the end; never reorder, retype, remove, or change SLOT.
library Pad3ArenaStore {
    uint8 internal constant STATE_NONE = 0;
    uint8 internal constant STATE_ACTIVE = 1;
    uint8 internal constant STATE_SETTLED = 2;

    uint256 internal constant BPS = 10_000;
    uint8 internal constant MIN_SIDES = 2;
    uint8 internal constant MAX_SIDES = 4;
    uint32 internal constant MIN_CLOSE_COUNTDOWN = 10 minutes;
    uint32 internal constant MAX_DURATION = 30 days;
    uint32 internal constant MIN_OVERTIME_WINDOW = 2 minutes;
    uint32 internal constant MAX_OVERTIME_WINDOW = 15 minutes;
    uint32 internal constant MIN_OVERTIME_STEP = 1 minutes;
    uint32 internal constant MAX_OVERTIME_STEP = 10 minutes;
    uint8 internal constant MIN_OVERTIMES = 3;
    uint8 internal constant MAX_OVERTIMES = 6;
    uint16 internal constant MAX_DESERTER_FEE_BPS = 500;
    uint16 internal constant LOOT_BPS = 6_000;
    uint16 internal constant REFUND_BPS = 3_000;
    uint16 internal constant ECO_BPS = 1_000;

    struct Arena {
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
        address[4] tokens;
        address[4] captains;
        uint40 lastScoreChangeAt;
    }

    /// @custom:storage-location erc7201:gang.pad3.arena
    struct Layout {
        bool open;
        bool permissionless;
        uint64 nextArenaId;
        address seedVault;
        address handlerAdmin;
        address buybackFactory;
        mapping(address account => bool) curators;
        mapping(uint64 arenaId => Arena) arenaOfId;
        mapping(address token => uint64) arenaOfToken;
        mapping(address token => uint256) sideBonusPool;
        mapping(address token => uint40) scoreReachedAt;
        mapping(address token => uint256) loserRefundPool;
        mapping(address token => uint256) loserRefundRemaining;
        mapping(address token => uint256) loserSupplySnapshot;
        mapping(address token => address) overflowModule;
    }

    /// @dev keccak256(abi.encode(uint256(keccak256("gang.pad3.arena")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant SLOT = 0x1972aa0c2222ee200920b01227a62dfc3bd933d31fd7cb58a9c6ba689e073100;

    function layout() internal pure returns (Layout storage l) {
        bytes32 s = SLOT;
        assembly ("memory-safe") {
            l.slot := s
        }
    }

    /// @dev Live score of an arena side: curve realQuote + sideBonusPool (deserter fees + seed).
    function scoreOf(mapping(address => IGangLaunchpad.Curve) storage curves, address token)
        internal
        view
        returns (uint256)
    {
        return uint256(curves[token].realQuote) + layout().sideBonusPool[token];
    }

    /// @dev True if `token` can trade on the bonding curve right now:
    ///      - non-arena tokens: always true (1 SLOAD)
    ///      - active arena before `endAt` with no KO winner yet: true
    ///      - settled arena: true ONLY for the winner (unlocks to normal open curve); false for losers
    function canTradeArena(address token) internal view returns (bool) {
        Layout storage l = layout();
        uint64 aid = l.arenaOfToken[token];
        return aid == 0 || _canTrade(l.arenaOfId[aid], token);
    }

    function _canTrade(Arena storage a, address token) private view returns (bool) {
        if (a.state == STATE_ACTIVE) {
            return a.winner == address(0) && (a.endAt == 0 || block.timestamp < a.endAt);
        }
        if (a.state == STATE_SETTLED) {
            return a.winner == token;
        }
        return false;
    }

    /// @dev Reverts `ArenaEnded` if `token` belongs to a frozen/ended arena or settled loser.
    function beforeTrade(address token) internal view returns (uint64 aid) {
        Layout storage l = layout();
        aid = l.arenaOfToken[token];
        if (aid != 0 && !_canTrade(l.arenaOfId[aid], token)) revert IGangArena.ArenaEnded();
    }

    /// @dev CurveLogic3 buy hook (called right before `_graduate` on normal buys; never on `buyArenaLoot`).
    function onBuy(mapping(address => IGangLaunchpad.Curve) storage curves, address token, bool graduates) internal {
        Layout storage l = layout();
        uint64 aid = l.arenaOfToken[token];
        if (aid == 0) return;
        Arena storage a = l.arenaOfId[aid];
        uint40 now_ = uint40(block.timestamp);
        a.lastScoreChangeAt = now_;
        if (a.state != STATE_ACTIVE) return;

        l.scoreReachedAt[token] = now_;

        if (graduates) {
            a.winner = token;
            a.leader = token;
            a.leaderReachedAt = now_;
            a.koTriggered = true;
            emit IGangArena.ArenaKO(aid, token, scoreOf(curves, token));
            return;
        }

        _updateLeader(curves, l, a, aid);
    }

    /// @dev During an active arena, deduct the deserter fee into the side's bonus pool and update the leader.
    function onSell(
        mapping(address => IGangLaunchpad.Curve) storage curves,
        uint64 aid,
        address token,
        uint256 netAfterProtocol
    ) internal returns (uint256 deserterFee) {
        if (aid == 0) return 0;
        Layout storage l = layout();
        Arena storage a = l.arenaOfId[aid];
        uint40 now_ = uint40(block.timestamp);
        a.lastScoreChangeAt = now_;
        if (a.state != STATE_ACTIVE) return 0;
        if (netAfterProtocol > 0) l.scoreReachedAt[token] = now_;
        if (a.deserterFeeBps > 0 && netAfterProtocol > 0) {
            deserterFee = (netAfterProtocol * a.deserterFeeBps) / BPS;
            if (deserterFee > 0) {
                uint256 newBonus = l.sideBonusPool[token] + deserterFee;
                l.sideBonusPool[token] = newBonus;
                emit IGangArena.DeserterFeeAccrued(aid, token, deserterFee, newBonus);
            }
        }
        _updateLeader(curves, l, a, aid);
    }

    /// @dev A change from one leader to another within the overtime window extends the scheduled end.
    function _updateLeader(
        mapping(address => IGangLaunchpad.Curve) storage curves,
        Layout storage l,
        Arena storage a,
        uint64 aid
    ) private {
        (address best, uint256 bestScore) = computeLeader(curves, a);
        address oldLeader = a.leader;
        if (best == oldLeader) return;
        if (
            oldLeader != address(0) && best != address(0) && a.endAt != 0 && a.overtimeUsed < a.maxOvertimes
                && block.timestamp + a.overtimeWindow >= a.endAt
        ) {
            a.endAt += a.overtimeStep;
            a.overtimeUsed += 1;
            emit IGangArena.ArenaOvertime(aid, best, a.overtimeUsed, a.endAt);
        }
        a.leader = best;
        a.leaderReachedAt = best == address(0) ? 0 : l.scoreReachedAt[best];
        if (best != address(0)) emit IGangArena.ArenaLeaderChanged(aid, best, bestScore);
    }

    /// @dev Quote helper for `CurveLogic3.quoteSell`: extra deserter fee deducted during an active arena.
    function quoteSellFee(address token, uint256 netAfterProtocol) internal view returns (uint256) {
        Layout storage l = layout();
        uint64 aid = l.arenaOfToken[token];
        if (aid == 0) return 0;
        Arena storage a = l.arenaOfId[aid];
        if (a.state != STATE_ACTIVE || a.deserterFeeBps == 0) return 0;
        return (netAfterProtocol * a.deserterFeeBps) / BPS;
    }

    /// @dev Live leader across `a.sideCount` (2–4) sides with active holders (`curves[t].sold > 0`).
    ///      Ties break by earliest `scoreReachedAt`, then lower index. Empty/0-holder sides never win.
    function computeLeader(mapping(address => IGangLaunchpad.Curve) storage curves, Arena storage a)
        internal
        view
        returns (address best, uint256 bestScore)
    {
        Layout storage l = layout();
        uint40 bestAt = type(uint40).max;
        uint8 n = a.sideCount;
        for (uint8 i; i < n; i++) {
            address t = a.tokens[i];
            if (curves[t].sold == 0) continue;
            uint256 s = scoreOf(curves, t);
            if (s == 0) continue;
            uint40 at = l.scoreReachedAt[t];
            if (s > bestScore || (s == bestScore && at < bestAt)) {
                best = t;
                bestScore = s;
                bestAt = at;
            }
        }
    }
}
