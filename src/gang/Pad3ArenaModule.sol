// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IGangLaunchpad} from "./interfaces/IGangLaunchpad.sol";
import {IGangLaunchpad3} from "./interfaces/IGangLaunchpad3.sol";
import {IGangArena} from "./interfaces/IGangArena.sol";
import {IGangAgentWindow} from "./interfaces/IGangAgentWindow.sol";
import {PadCommon} from "./PadCommon.sol";
import {CurveLogic3} from "./CurveLogic3.sol";
import {Pad3AgentWindowStore} from "./Pad3AgentWindowStore.sol";
import {Pad3ArenaStore} from "./Pad3ArenaStore.sol";

interface IArenaWBNB {
    function deposit() external payable;
    function withdraw(uint256 wad) external;
}

interface IArenaHandlerAdmin {
    function moduleOf(address module) external view returns (address factory);
}

interface IArenaBuyback {
    function dev() external view returns (address);
    function token() external view returns (address);
    function buybackBps() external view returns (uint16);
    function pendingAt() external view returns (uint64);
    function bind(address token_) external;
    function split() external;
}

/// @title Pad3ArenaModule — GangLaunchpad 3.0's AI Arena / Token Battle Royale module
/// @notice Delegatecalled from Pad3Module's fallback (which itself is delegatecalled from GangLaunchpad3), running in
///         the proxy's storage with the proxy's balance and original msg.sender.
/// @dev STORAGE: exact mirror of GangLaunchpad3's slots 0–19 (verified by GangLaunchpad3LayoutTest); all arena state
///      lives in Pad3ArenaStore's ERC-7201 namespace.
contract Pad3ArenaModule is IGangLaunchpad, IGangArena, Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint8 internal constant KIND_CURVE = CurveLogic3.KIND;
    uint8 public constant TOKEN_VERSION = 1;
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    // ---------------------------------------------------------------- mirror of GangLaunchpad3's layout (slot 3 on)
    Config internal _config;
    mapping(address => address) internal bridgePoolOf;
    mapping(address router => bool) internal routers;
    mapping(address token => uint8) internal kindOf;
    mapping(address token => Curve) internal curves;
    mapping(address token => Sale) internal _sales;
    mapping(address token => mapping(address user => Position)) internal positions;
    mapping(address token => string) internal logoURIOf;
    mapping(address quote => uint256) internal owedFee;
    address[] internal allTokens;
    mapping(address token => uint256) internal creatorFeeOf;
    mapping(address token => uint256) internal gradTargetOf;
    mapping(address token => uint8) internal tokenVersionOf;
    mapping(address caller => bool) internal isCaller;

    // ---------------------------------------------------------------- pad dependencies (immutables)
    address internal immutable quoteRegistry;
    address internal immutable dividendVault;
    address internal immutable platformBucket;
    address internal immutable taxHandler;
    address internal immutable tokenDeployer;
    address internal immutable wbnb;

    constructor(
        address quoteRegistry_,
        address dividendVault_,
        address platformBucket_,
        address taxHandler_,
        address tokenDeployer_,
        address wbnb_
    ) Ownable(address(0xdEaD)) {
        if (
            quoteRegistry_ == address(0) || dividendVault_ == address(0) || platformBucket_ == address(0)
                || taxHandler_ == address(0) || tokenDeployer_ == address(0) || wbnb_ == address(0)
        ) revert ZeroAddress();
        quoteRegistry = quoteRegistry_;
        dividendVault = dividendVault_;
        platformBucket = platformBucket_;
        taxHandler = taxHandler_;
        tokenDeployer = tokenDeployer_;
        wbnb = wbnb_;
    }

    // ---------------------------------------------------------------- admin
    function setArenaOpen(bool open, bool permissionless) external onlyOwner {
        Pad3ArenaStore.Layout storage l = Pad3ArenaStore.layout();
        l.open = open;
        l.permissionless = permissionless;
        emit ArenaOpenSet(open, permissionless);
    }

    function setArenaCurator(address curator, bool allowed) external onlyOwner {
        if (curator == address(0)) revert ZeroAddress();
        Pad3ArenaStore.layout().curators[curator] = allowed;
        emit ArenaCuratorSet(curator, allowed);
    }

    function setArenaDeps(address seedVault, address handlerAdmin, address buybackFactory) external onlyOwner {
        if (seedVault == address(this)) revert ZeroAddress();
        Pad3ArenaStore.Layout storage l = Pad3ArenaStore.layout();
        l.seedVault = seedVault;
        l.handlerAdmin = handlerAdmin;
        l.buybackFactory = buybackFactory;
        emit ArenaDepsSet(seedVault, handlerAdmin, buybackFactory);
    }

    // ---------------------------------------------------------------- create arena
    function createArena(ArenaSideInput[] calldata sides, ArenaParams calldata params)
        external
        payable
        nonReentrant
        returns (uint64 arenaId, address[] memory tokens)
    {
        Pad3ArenaStore.Layout storage l = Pad3ArenaStore.layout();
        if (!l.open) revert ArenaClosed();
        if (!l.permissionless && msg.sender != owner() && !l.curators[msg.sender]) revert NotArenaCurator();

        uint256 n = sides.length;
        if (n < Pad3ArenaStore.MIN_SIDES || n > Pad3ArenaStore.MAX_SIDES) revert BadArenaParams();
        if (
            params.duration != 0
                && (params.duration < Pad3ArenaStore.MIN_DURATION || params.duration > Pad3ArenaStore.MAX_DURATION)
        ) revert BadArenaParams();
        if (
            params.overtimeWindow > Pad3ArenaStore.MAX_OVERTIME_WINDOW
                || params.overtimeStep > Pad3ArenaStore.MAX_OVERTIME_STEP
                || params.maxOvertimes > Pad3ArenaStore.MAX_OVERTIMES
                || params.deserterFeeBps > Pad3ArenaStore.MAX_DESERTER_FEE_BPS
        ) revert BadArenaParams();
        if (
            params.agentWindowMinutes != 0
                && (params.agentWindowMinutes < Pad3AgentWindowStore.MIN_MINUTES
                    || params.agentWindowMinutes > Pad3AgentWindowStore.MAX_MINUTES
                    || (params.duration != 0 && uint256(params.agentWindowMinutes) * 60 >= params.duration))
        ) revert BadArenaParams();
        if (params.seedAmount % n != 0) revert BadArenaParams();

        bool taxed = params.buyTaxBps != 0 || params.sellTaxBps != 0;
        if (taxed) {
            if (
                params.buyTaxBps < CurveLogic3.MIN_TAX_BPS || params.buyTaxBps > CurveLogic3.MAX_TAX_BPS
                    || params.sellTaxBps < CurveLogic3.MIN_TAX_BPS || params.sellTaxBps > CurveLogic3.MAX_TAX_BPS
            ) revert BadArenaParams();
            if (l.handlerAdmin == address(0) || l.buybackFactory == address(0)) revert BadOverflowModule();
        }

        address quote = params.quote == address(0) ? wbnb : params.quote;
        _pullSeed(quote, params.seedAmount);

        arenaId = ++l.nextArenaId;
        Pad3ArenaStore.Arena storage a = l.arenaOfId[arenaId];
        uint40 startAt = uint40(block.timestamp);
        uint40 endAt = params.duration == 0 ? 0 : uint40(block.timestamp + params.duration);
        a.state = Pad3ArenaStore.STATE_ACTIVE;
        a.sideCount = uint8(n);
        a.maxOvertimes = params.maxOvertimes;
        a.deserterFeeBps = params.deserterFeeBps;
        a.lootBps = Pad3ArenaStore.LOOT_BPS;
        a.refundBps = Pad3ArenaStore.REFUND_BPS;
        a.startAt = startAt;
        a.endAt = endAt;
        a.overtimeWindow = params.overtimeWindow;
        a.overtimeStep = params.overtimeStep;
        a.creator = msg.sender;
        a.quote = quote;

        tokens = new address[](n);
        Deps memory d = _deps();
        uint256 seedEach = params.seedAmount / n;
        uint40 openAt =
            params.agentWindowMinutes == 0 ? 0 : uint40(block.timestamp + uint256(params.agentWindowMinutes) * 60);

        for (uint256 i; i < n; i++) {
            ArenaSideInput calldata s = sides[i];
            address mod = s.overflowModule;
            if (taxed) {
                _checkOverflowModule(l, mod, sides, i);
            } else if (mod != address(0)) {
                revert BadOverflowModule();
            }

            TaxConfig memory tax = taxed
                ? TaxConfig({
                    buyTaxBps: params.buyTaxBps, sellTaxBps: params.sellTaxBps, dividendBps: 0, recipient: mod
                })
                : TaxConfig({buyTaxBps: 0, sellTaxBps: 0, dividendBps: 0, recipient: address(0)});

            address tok = CurveLogic3.create(
                _config,
                curves,
                bridgePoolOf,
                d,
                s.name,
                s.symbol,
                s.logoURI,
                s.metaURI,
                quote,
                params.refPool,
                tax,
                params.gradBnb
            );

            kindOf[tok] = KIND_CURVE;
            tokenVersionOf[tok] = TOKEN_VERSION;
            emit IGangLaunchpad3.TokenVersionSet(tok, TOKEN_VERSION);
            logoURIOf[tok] = s.logoURI;
            gradTargetOf[tok] = params.gradBnb;
            allTokens.push(tok);

            if (openAt != 0) {
                Pad3AgentWindowStore.layout().openAt[tok] = openAt;
                emit IGangAgentWindow.AgentWindowSet(tok, openAt);
            }

            if (mod != address(0)) {
                IArenaBuyback(mod).bind(tok);
                l.overflowModule[tok] = mod;
            }

            a.tokens[i] = tok;
            a.captains[i] = s.captain;
            l.arenaOfToken[tok] = arenaId;
            l.scoreReachedAt[tok] = startAt;
            tokens[i] = tok;

            if (seedEach > 0) {
                l.sideBonusPool[tok] = seedEach;
            }
        }

        emit ArenaCreated(arenaId, msg.sender, quote, startAt, endAt, params.deserterFeeBps, params.seedAmount, tokens);
    }

    // ---------------------------------------------------------------- ops close for open-ended arenas
    /// @notice For an open-ended campaign arena (`endAt == 0`), the arena creator or pad owner can trigger closure
    ///         immediately (`countdownSeconds == 0`) or start a final sprint countdown (up to `MAX_DURATION`).
    ///         Cannot shorten a timed arena whose `endAt` is already fixed.
    function scheduleArenaEnd(uint64 arenaId, uint32 countdownSeconds) external {
        Pad3ArenaStore.Arena storage a = Pad3ArenaStore.layout().arenaOfId[arenaId];
        if (a.state == Pad3ArenaStore.STATE_NONE) revert ArenaNotFound();
        if (a.state != Pad3ArenaStore.STATE_ACTIVE || a.winner != address(0) || a.endAt != 0) {
            revert BadArenaParams();
        }
        if (msg.sender != owner() && msg.sender != a.creator) revert NotArenaCurator();
        if (countdownSeconds > Pad3ArenaStore.MAX_DURATION) revert BadArenaParams();

        uint40 endAt = uint40(block.timestamp + countdownSeconds);
        a.endAt = endAt;
        emit ArenaEndScheduled(arenaId, msg.sender, endAt);
    }

    // ---------------------------------------------------------------- settle arena (permissionless)
    function settleArena(uint64 arenaId) external nonReentrant {
        Pad3ArenaStore.Layout storage l = Pad3ArenaStore.layout();
        Pad3ArenaStore.Arena storage a = l.arenaOfId[arenaId];
        if (a.state == Pad3ArenaStore.STATE_NONE) revert ArenaNotFound();
        if (a.state != Pad3ArenaStore.STATE_ACTIVE) revert ArenaNotSettleable();
        if (a.winner == address(0) && (a.endAt == 0 || block.timestamp < a.endAt)) revert ArenaNotSettleable();

        address winner = a.winner;
        if (winner == address(0)) {
            (winner,) = Pad3ArenaStore.computeLeader(curves, a);
        }

        a.state = Pad3ArenaStore.STATE_SETTLED;
        a.winner = winner;

        if (winner == address(0)) {
            uint256 swept;
            uint8 count = a.sideCount;
            for (uint8 i; i < count; i++) {
                address tok = a.tokens[i];
                uint256 b = l.sideBonusPool[tok];
                if (b > 0) {
                    l.sideBonusPool[tok] = 0;
                    swept += b;
                }
            }
            if (swept > 0) {
                address dest = l.seedVault != address(0) ? l.seedVault : a.creator;
                IERC20(a.quote).safeTransfer(dest, swept);
            }
            emit ArenaSettled(arenaId, address(0), 0, 0, 0, 0, swept);
            return;
        }

        address quote = a.quote;
        uint256 totalLoot;
        uint256 totalRefund;
        uint256 totalEco;
        uint8 n = a.sideCount;

        for (uint8 i; i < n; i++) {
            address tok = a.tokens[i];
            if (tok == winner) {
                uint256 winBonus = l.sideBonusPool[tok];
                if (winBonus > 0) {
                    l.sideBonusPool[tok] = 0;
                    totalLoot += winBonus;
                }
                continue;
            }

            Curve storage cv = curves[tok];
            uint256 loserTotal = uint256(cv.realQuote) + l.sideBonusPool[tok];
            cv.realQuote = 0;
            l.sideBonusPool[tok] = 0;
            if (loserTotal == 0) continue;

            uint256 sold = cv.sold;
            l.loserSupplySnapshot[tok] = sold;

            if (sold == 0) {
                // Nobody holds loser tokens (e.g. only seed bonus): never trap 30% in an unclaimable refund pool.
                uint256 eco = (loserTotal * Pad3ArenaStore.ECO_BPS) / Pad3ArenaStore.BPS;
                totalEco += eco;
                totalLoot += loserTotal - eco;
            } else {
                uint256 loot = (loserTotal * a.lootBps) / Pad3ArenaStore.BPS;
                uint256 refund = (loserTotal * a.refundBps) / Pad3ArenaStore.BPS;
                uint256 eco = loserTotal - loot - refund;
                l.loserRefundPool[tok] = refund;
                l.loserRefundRemaining[tok] = refund;
                totalLoot += loot;
                totalRefund += refund;
                totalEco += eco;
            }
        }

        Deps memory d = _deps();
        if (totalEco > 0) {
            uint256 toPlatform = totalEco / 2;
            uint256 toSeed = totalEco - toPlatform;
            if (l.seedVault != address(0) && toSeed > 0) {
                IERC20(quote).safeTransfer(l.seedVault, toSeed);
            } else {
                toPlatform += toSeed;
            }
            if (toPlatform > 0) PadCommon.toPlatform(d, quote, toPlatform);
        }

        uint256 curveSpent;
        uint256 overflow = totalLoot;
        if (totalLoot > 0 && !curves[winner].graduated) {
            (, curveSpent, overflow) = CurveLogic3.buyArenaLoot(_config, curves, creatorFeeOf, d, winner, totalLoot);
        }

        uint256 toBuyback;
        if (overflow > 0) {
            address mod = l.overflowModule[winner];
            if (_isSafeBuyback(mod, winner)) {
                toBuyback = overflow;
                IERC20(quote).safeTransfer(mod, overflow);
                try IArenaBuyback(mod).split{gas: 200_000}() {} catch {}
            } else if (l.seedVault != address(0)) {
                IERC20(quote).safeTransfer(l.seedVault, overflow);
            } else {
                PadCommon.toPlatform(d, quote, overflow);
            }
        }

        emit ArenaSettled(arenaId, winner, totalLoot, curveSpent, toBuyback, totalRefund, totalEco);
    }

    // ---------------------------------------------------------------- loser 30% permanent refund
    function claimLoserRefund(address loserToken) external nonReentrant returns (uint256 payout) {
        Pad3ArenaStore.Layout storage l = Pad3ArenaStore.layout();
        uint64 aid = l.arenaOfToken[loserToken];
        if (aid == 0) revert NotSettledLoser();
        Pad3ArenaStore.Arena storage a = l.arenaOfId[aid];
        if (a.state != Pad3ArenaStore.STATE_SETTLED || a.winner == loserToken) revert NotSettledLoser();

        uint256 pool = l.loserRefundPool[loserToken];
        uint256 supply = l.loserSupplySnapshot[loserToken];
        uint256 remaining = l.loserRefundRemaining[loserToken];
        if (pool == 0 || supply == 0 || remaining == 0) revert NothingToClaim();

        uint256 bal = IERC20(loserToken).balanceOf(msg.sender);
        if (bal == 0) revert NothingToClaim();

        payout = (pool * bal) / supply;
        if (payout > remaining) payout = remaining;
        if (payout == 0) revert NothingToClaim();

        l.loserRefundRemaining[loserToken] = remaining - payout;
        // Pad is GangToken's `launchpad`, so locked loser tokens can move straight from user -> DEAD with user approval.
        IERC20(loserToken).safeTransferFrom(msg.sender, DEAD, bal);

        _sendQuote(a.quote, msg.sender, payout);
        emit LoserRefundClaimed(aid, loserToken, msg.sender, bal, payout);
    }

    // ---------------------------------------------------------------- views
    function getArena(uint64 arenaId) external view returns (ArenaView memory v) {
        Pad3ArenaStore.Arena storage a = Pad3ArenaStore.layout().arenaOfId[arenaId];
        v = ArenaView({
            id: a.state == Pad3ArenaStore.STATE_NONE ? 0 : arenaId,
            state: a.state,
            sideCount: a.sideCount,
            overtimeUsed: a.overtimeUsed,
            maxOvertimes: a.maxOvertimes,
            koTriggered: a.koTriggered,
            deserterFeeBps: a.deserterFeeBps,
            lootBps: a.lootBps,
            refundBps: a.refundBps,
            startAt: a.startAt,
            endAt: a.endAt,
            overtimeWindow: a.overtimeWindow,
            overtimeStep: a.overtimeStep,
            creator: a.creator,
            quote: a.quote,
            winner: a.winner,
            leader: a.leader,
            leaderReachedAt: a.leaderReachedAt
        });
    }

    function getArenaSides(uint64 arenaId) external view returns (SideView[] memory out) {
        Pad3ArenaStore.Layout storage l = Pad3ArenaStore.layout();
        Pad3ArenaStore.Arena storage a = l.arenaOfId[arenaId];
        uint8 n = a.sideCount;
        out = new SideView[](n);
        for (uint8 i; i < n; i++) {
            address tok = a.tokens[i];
            Curve storage cv = curves[tok];
            uint256 bonus = l.sideBonusPool[tok];
            out[i] = SideView({
                token: tok,
                captain: a.captains[i],
                overflowModule: l.overflowModule[tok],
                realQuote: cv.realQuote,
                bonusPool: bonus,
                score: uint256(cv.realQuote) + bonus,
                gradAmt: cv.gradAmt,
                graduated: cv.graduated,
                loserRefundPool: l.loserRefundPool[tok],
                loserRefundRemaining: l.loserRefundRemaining[tok],
                loserSupplySnapshot: l.loserSupplySnapshot[tok]
            });
        }
    }

    function arenaOfToken(address token) external view returns (uint64) {
        return Pad3ArenaStore.layout().arenaOfToken[token];
    }

    function arenaCount() external view returns (uint64) {
        return Pad3ArenaStore.layout().nextArenaId;
    }

    function arenaConfig()
        external
        view
        returns (bool open, bool permissionless, address seedVault, address handlerAdmin, address buybackFactory)
    {
        Pad3ArenaStore.Layout storage l = Pad3ArenaStore.layout();
        return (l.open, l.permissionless, l.seedVault, l.handlerAdmin, l.buybackFactory);
    }

    function isArenaCurator(address who) external view returns (bool) {
        return Pad3ArenaStore.layout().curators[who];
    }

    function previewLoserRefund(address loserToken, address user)
        external
        view
        returns (uint256 tokenBalance, uint256 refundAmount)
    {
        Pad3ArenaStore.Layout storage l = Pad3ArenaStore.layout();
        uint64 aid = l.arenaOfToken[loserToken];
        if (aid == 0) return (0, 0);
        Pad3ArenaStore.Arena storage a = l.arenaOfId[aid];
        if (a.state != Pad3ArenaStore.STATE_SETTLED || a.winner == loserToken) return (0, 0);
        tokenBalance = IERC20(loserToken).balanceOf(user);
        uint256 supply = l.loserSupplySnapshot[loserToken];
        uint256 pool = l.loserRefundPool[loserToken];
        uint256 remaining = l.loserRefundRemaining[loserToken];
        if (tokenBalance == 0 || supply == 0 || pool == 0 || remaining == 0) return (tokenBalance, 0);
        refundAmount = (pool * tokenBalance) / supply;
        if (refundAmount > remaining) refundAmount = remaining;
    }

    function canSettleArena(uint64 arenaId) external view returns (bool) {
        Pad3ArenaStore.Arena storage a = Pad3ArenaStore.layout().arenaOfId[arenaId];
        return a.state == Pad3ArenaStore.STATE_ACTIVE
            && (a.winner != address(0) || (a.endAt != 0 && block.timestamp >= a.endAt));
    }

    // ---------------------------------------------------------------- internal
    function _pullSeed(address quote, uint256 amount) internal {
        if (amount == 0) {
            if (msg.value != 0) revert IGangLaunchpad3.BadMsgValue();
            return;
        }
        if (quote == wbnb && msg.value > 0) {
            if (msg.value != amount) revert IGangLaunchpad3.BadMsgValue();
            IArenaWBNB(wbnb).deposit{value: amount}();
        } else {
            if (msg.value != 0) revert IGangLaunchpad3.BadMsgValue();
            PadCommon.pullExact(quote, amount);
        }
    }

    function _checkOverflowModule(
        Pad3ArenaStore.Layout storage l,
        address mod,
        ArenaSideInput[] calldata sides,
        uint256 idx
    ) internal view {
        if (mod == address(0)) revert BadOverflowModule();
        for (uint256 j; j < idx; j++) {
            if (sides[j].overflowModule == mod) revert BadOverflowModule();
        }
        if (IArenaHandlerAdmin(l.handlerAdmin).moduleOf(mod) != l.buybackFactory) revert BadOverflowModule();
        IArenaBuyback b = IArenaBuyback(mod);
        if (
            b.dev() != msg.sender || b.token() != address(0) || b.buybackBps() != Pad3ArenaStore.BPS
                || b.pendingAt() != 0
        ) {
            revert BadOverflowModule();
        }
    }

    function _isSafeBuyback(address mod, address winner) internal view returns (bool) {
        if (mod == address(0)) return false;
        try IArenaBuyback(mod).token() returns (address t) {
            if (t != winner) return false;
        } catch {
            return false;
        }
        try IArenaBuyback(mod).buybackBps() returns (uint16 bps) {
            return bps == Pad3ArenaStore.BPS;
        } catch {
            return false;
        }
    }

    function _sendQuote(address quote, address to, uint256 amount) internal {
        if (amount == 0) return;
        if (quote == wbnb) {
            IArenaWBNB(wbnb).withdraw(amount);
            (bool ok,) = to.call{value: amount}("");
            if (!ok) {
                IArenaWBNB(wbnb).deposit{value: amount}();
                IERC20(wbnb).safeTransfer(to, amount);
            }
        } else {
            IERC20(quote).safeTransfer(to, amount);
        }
    }

    function _deps() internal view returns (Deps memory) {
        return Deps({
            quoteRegistry: quoteRegistry,
            dividendVault: dividendVault,
            platformBucket: platformBucket,
            taxHandler: taxHandler,
            tokenDeployer: tokenDeployer,
            wbnb: wbnb
        });
    }
}
