// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SharedPlatformFeeBucket} from "../src/common/SharedPlatformFeeBucket.sol";
import {GangLaunchpad3} from "../src/gang/GangLaunchpad3.sol";
import {GangBuybackSplitterFactory} from "../src/gang/GangBuybackSplitterFactory.sol";
import {GangBuybackSplitter} from "../src/gang/GangBuybackSplitter.sol";
import {Pad3Module} from "../src/gang/Pad3Module.sol";
import {Pad3VanityDeployer} from "../src/gang/Pad3VanityDeployer.sol";
import {QuoteRegistry} from "../src/launchpad-v2/QuoteRegistry.sol";
import {PadCommon} from "../src/gang/PadCommon.sol";
import {IGangSwapPad} from "../src/gang/interfaces/IGangSwapPad.sol";
import {IGangAgentWindow} from "../src/gang/interfaces/IGangAgentWindow.sol";
import {IGangArena} from "../src/gang/interfaces/IGangArena.sol";
import {IGangGradReward, IGangGradRewardBase} from "../src/gang/interfaces/IGangGradReward.sol";
import {Pad3VanitySalt} from "./Pad3VanitySalt.sol";
import {IOpenMigrator, IOpenFactory, IOpenBoost, IOpenRouter, IOpenWbnb} from "./OpenGangSwap.s.sol";
import {IOpenV2Fees, IOpenV2Pair} from "./OpenGangSwapV2.s.sol";
import {GangTestnetRefs as T} from "../config/GangDeployRefs.sol";

interface IChapelFactory {
    function createPair(address a, address b) external returns (address);
    function getPair(address a, address b) external view returns (address);
}

interface IChapelPair is IOpenV2Pair {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function quoteIs0() external view returns (bool);
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 time);
    function mint(address to) external returns (uint256);
}

interface IChapelBoost is IOpenBoost {
    function nextStep(address token) external view returns (uint256 quoteIn, bool ready);
}

contract ChapelTestGang is ERC20 {
    constructor(address to) ERC20("Test GANG", "tGANG") {
        _mint(to, 100_000_000 ether);
    }
}

/// @notice Quotes, executes, and checks both swaps in one testnet transaction.
contract ChapelSwapProbe {
    address public immutable owner;

    constructor(address owner_) {
        require(block.chainid == 97, "Chapel only");
        owner = owner_;
    }

    function roundTrip(
        address router,
        address quote,
        address token,
        uint256 amount,
        IChapelPair pair,
        IOpenV2Fees platformFees,
        SharedPlatformFeeBucket bucket
    ) external returns (uint256 quoteOut, uint256 platformPaid) {
        require(msg.sender == owner, "owner");
        require(IERC20(quote).transferFrom(owner, address(this), amount), "probe funding");
        uint256 before = pair.feeAccrued();
        uint256 tokens = _swap(router, quote, token, amount);
        require(pair.feeAccrued() - before == amount / 100, "buy fee");
        before = pair.feeAccrued();
        quoteOut = _swap(router, token, quote, tokens);
        require(pair.feeAccrued() - before == Math.ceilDiv(quoteOut, 99), "sell fee");
        require(IERC20(quote).transfer(owner, quoteOut), "probe refund");

        if (address(platformFees) != address(0)) {
            before = bucket.accruedQuote(quote);
            platformPaid = pair.feeAccrued() + platformFees.pendingPlatform();
            platformFees.collect(address(pair));
            require(platformPaid > 0 && bucket.accruedQuote(quote) - before == platformPaid, "platform share");
            require(platformFees.creatorFeeOf(token) == 0 && !platformFees.windowClosed(token), "platform window");
        }
    }

    function stepIfReady(IChapelBoost boost, address token) external returns (bool ran) {
        require(msg.sender == owner, "owner");
        (, bool ready) = boost.nextStep(token);
        if (!ready) return false;
        (uint256 spent, uint256 burned) = boost.step(token);
        require(spent > 0 && burned > 0, "boost progress");
        return true;
    }

    function _swap(address router, address from, address to, uint256 amount) private returns (uint256 received) {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (from, to);
        uint256 minOut = IOpenRouter(router).getAmountsOut(amount, path)[1];
        uint256 before = IERC20(to).balanceOf(address(this));
        require(IERC20(from).approve(router, amount), "router approve");
        IOpenRouter(router).swapExactTokensForTokens(amount, minOut, path, address(this), block.timestamp);
        received = IERC20(to).balanceOf(address(this)) - before;
        require(received == minOut && received > 0, "swap amount");
    }
}

/// @notice Chain 97 acceptance for quoted GangSwap and timed Arena closure.
/// @dev CHAPEL_STEP selects one phase. Funding and trades use the verified testnet signer.
contract Pad3ChapelQuoteAcceptance is Script {
    uint256 internal constant TIER = 6 ether;
    uint256 internal constant LIQUIDITY_BNB = 0.0001 ether;
    uint256 internal constant LIQUIDITY_QUOTE = 100 ether;
    uint256 internal constant REWARD = 1 ether;
    uint256 internal constant ARENA_SEED = 0.000001 ether;
    uint256 internal constant ARENA_RED = 0.000002 ether;
    uint256 internal constant ARENA_BLUE = 0.000001 ether;

    uint256 internal pk;
    address internal dev;
    GangLaunchpad3 internal pad;

    function run() external {
        require(block.chainid == 97, "Chapel only");
        pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        dev = vm.addr(pk);
        require(dev == vm.envAddress("CHAPEL_ADDRESS"), "signer");
        pad = GangLaunchpad3(payable(vm.envAddress("GANG_PAD3")));
        require(pad.wbnb() == T.WBNB && pad.owner() == dev, "pad");
        bytes32 step = keccak256(bytes(vm.envString("CHAPEL_STEP")));
        if (step == keccak256("quote")) _quote();
        else if (step == keccak256("register")) _register(false);
        else if (step == keccak256("clear")) _register(true);
        else if (step == keccak256("fixed-refusal")) _fixedRefusal();
        else if (step == keccak256("curves")) _curves();
        else if (step == keccak256("graduate")) _graduate();
        else if (step == keccak256("boost")) _boost();
        else if (step == keccak256("window")) _window(false);
        else if (step == keccak256("closing")) _window(true);
        else if (step == keccak256("creator")) _creator();
        else if (step == keccak256("arena")) _arena();
        else if (step == keccak256("schedule-arena")) _scheduleArena();
        else if (step == keccak256("settle-arena")) _settleArena();
        else revert("step");
    }

    function _quote() internal {
        vm.startBroadcast(pk);
        ChapelTestGang q = new ChapelTestGang(dev);
        address pair = IChapelFactory(T.PANCAKE_V2_FACTORY).createPair(T.WBNB, address(q));
        IOpenWbnb(T.WBNB).deposit{value: LIQUIDITY_BNB}();
        require(IERC20(T.WBNB).transfer(pair, LIQUIDITY_BNB), "WBNB seed");
        require(q.transfer(pair, LIQUIDITY_QUOTE), "quote seed");
        require(IChapelPair(pair).mint(dev) > 0, "LP seed");
        vm.stopBroadcast();
        console.log("GANGSWAP_QUOTE", address(q));
        console.log("REFERENCE_PAIR", pair);
        console.log("LIQUIDITY_BNB_WEI", LIQUIDITY_BNB);
        console.log("FIXED_GRADUATION", _fixedAmount(address(q)));
    }

    function _fixedAmount(address q) internal view returns (uint256) {
        IChapelPair p = IChapelPair(IChapelFactory(T.PANCAKE_V2_FACTORY).getPair(T.WBNB, q));
        (uint112 r0, uint112 r1,) = p.getReserves();
        return p.token0() == q ? Math.mulDiv(PadCommon.REF_BNB, r0, r1) : Math.mulDiv(PadCommon.REF_BNB, r1, r0);
    }

    function _register(bool clear) internal {
        address q = vm.envAddress("GANGSWAP_QUOTE");
        QuoteRegistry registry = pad.quoteRegistry();
        require(registry.owner() == dev, "registry owner");
        uint256 fixedGrad = clear ? 0 : vm.envOr("CHAPEL_FIXED_RESTORE", uint256(0));
        if (!clear && fixedGrad == 0) fixedGrad = _fixedAmount(q);
        require(clear || fixedGrad > 0, "fixed amount");
        vm.broadcast(pk);
        registry.setQuote(q, true, fixedGrad);
        require(pad.quoteRegistry().graduationAmount(q) == fixedGrad, "registry readback");
        console.log("FIXED_GRADUATION", fixedGrad);
    }

    function _requireRevert(address target, bytes memory data, bytes4 reason) internal {
        uint256 snapshot = vm.snapshotState();
        vm.prank(dev, dev);
        (bool ok, bytes memory result) = target.call(data);
        require(vm.revertToState(snapshot), "refusal snapshot");
        require(!ok && bytes4(result) == reason, "unexpected refusal");
    }

    function _quoted(address q, address mig, string memory name, string memory symbol)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(IGangSwapPad.createGangSwapQuoted, (name, symbol, "", "", q, address(0), TIER, mig));
    }

    function _fixedRefusal() internal {
        address q = vm.envAddress("GANGSWAP_QUOTE");
        address mig = IGangSwapPad(address(pad)).gangSwapMigratorFor(q);
        require(mig != address(0) && pad.quoteRegistry().graduationAmount(q) == 0, "registry state");
        _requireRevert(
            address(pad),
            _quoted(q, mig, "Chapel fixed amount", "TQF"),
            IGangSwapPad.GangSwapQuoteNeedsFixedGrad.selector
        );
        console.log("GangSwapQuoteNeedsFixedGrad");
    }

    function _curveCreate(string memory name, string memory symbol, bytes memory data, bool window)
        internal
        returns (address token)
    {
        Pad3Module mod = Pad3Module(payable(address(pad)));
        address deployer = mod.vanityDeployer();
        address predicted;
        if (deployer != address(0)) {
            bytes32 hash = Pad3VanityDeployer(deployer).tokenInitCodeHash(name, symbol, "", address(0), 0, 0, false);
            vm.pauseGasMetering();
            (bytes32 salt, address tokenAt) = Pad3VanitySalt.find(deployer, dev, hash);
            vm.resumeGasMetering();
            require(tokenAt.code.length == 0, "token address");
            predicted = tokenAt;
            data = abi.encodeCall(Pad3Module.createWithSalt, (salt, data));
        }
        if (window) data = abi.encodeCall(IGangAgentWindow.createWithAgentWindow, (uint16(1), data));
        vm.broadcast(pk);
        (bool ok, bytes memory result) = address(pad).call(data);
        if (!ok) {
            assembly ("memory-safe") { revert(add(result, 32), mload(result)) }
        }
        token = abi.decode(result, (address));
        require(predicted == address(0) || token == predicted, "token readback");
    }

    function _curves() internal {
        IGangSwapPad gs = IGangSwapPad(address(pad));
        address q = vm.envAddress("GANGSWAP_QUOTE");
        address mig = gs.gangSwapMigratorFor(q);
        address wbnbMig = gs.gangSwapMigrator();
        require(mig != address(0) && wbnbMig != address(0) && mig != wbnbMig, "migrators");
        _requireRevert(
            address(pad), _quoted(q, wbnbMig, "Chapel quote", "TQG"), IGangSwapPad.GangSwapVersionChanged.selector
        );
        console.log("GangSwapVersionChanged");

        address t = _curveCreate("Chapel quoted swap", "TQG", _quoted(q, mig, "Chapel quoted swap", "TQG"), true);
        IGangGradRewardBase.GradConfig memory cfg =
            IGangGradRewardBase.GradConfig(uint128(REWARD), 1, 1, 0, 0, 30 days, 0, 0);
        uint256 before = IERC20(q).balanceOf(dev);
        vm.broadcast(pk);
        require(IERC20(q).approve(address(pad), REWARD), "reward approve");
        address r = _curveCreate(
            "Chapel quoted reward",
            "TQR",
            abi.encodeCall(
                IGangSwapPad.createGangSwapQuotedWithGradReward,
                ("Chapel quoted reward", "TQR", "", "", q, address(0), TIER, mig, cfg)
            ),
            true
        );
        require(before - IERC20(q).balanceOf(dev) == REWARD, "reward funding");
        require(IGangGradReward(address(pad)).gradReward(r).pot == REWARD, "reward pot");
        address w = _curveCreate(
            "Chapel WBNB swap",
            "TQW",
            abi.encodeCall(IGangSwapPad.createGangSwap, ("Chapel WBNB swap", "TQW", "", "", TIER, wbnbMig)),
            false
        );
        require(gs.gangSwapMigratorOf(t) == mig && gs.gangSwapMigratorOf(r) == mig, "quoted token migrator");
        require(gs.gangSwapMigratorOf(w) == wbnbMig, "WBNB token migrator");
        (,,,, uint128 grad,,,,,,, address ref) = pad.curves(t);
        require(
            grad == Math.mulDiv(pad.quoteRegistry().graduationAmount(q), TIER, PadCommon.REF_BNB) && ref == address(0),
            "graduation target"
        );
        console.log("QUOTED_TOKEN", t);
        console.log("REWARD_TOKEN", r);
        console.log("WBNB_TOKEN", w);
        console.log("QUOTED_GRADUATION", grad);
        console.log("OPEN_AT", IGangAgentWindow(address(pad)).agentOpenAt(r));
    }

    function _pair(address token, address q, address mig) internal view returns (IChapelPair pair) {
        (uint8 status, address quote, address a,,) = pad.getTokenInfo(token);
        require(
            status == 4 && quote == q && a == IOpenFactory(IOpenMigrator(mig).factory()).getPair(token, q),
            "quoted graduation"
        );
        pair = IChapelPair(a);
        require((pair.quoteIs0() ? pair.token0() : pair.token1()) == q, "pair quote");
    }

    function _graduate() internal {
        address q = vm.envAddress("GANGSWAP_QUOTE");
        address mig = IGangSwapPad(address(pad)).gangSwapMigratorFor(q);
        address t = vm.envAddress("QUOTED_TOKEN");
        address r = vm.envAddress("REWARD_TOKEN");
        require(
            !IGangAgentWindow(address(pad)).walletCapOn(t) && !IGangAgentWindow(address(pad)).walletCapOn(r),
            "wait for agent windows"
        );
        require(pad.agentGateEnabled(), "reward agent gate");
        uint256 gross = Pad3Module(payable(address(pad))).gradAmtOf(t) * 2;
        vm.startBroadcast(pk);
        require(IERC20(q).approve(address(pad), gross * 2), "curve approve");
        pad.buy(t, gross, 0);
        pad.buy(r, gross, 0);
        vm.stopBroadcast();
        IChapelPair pair = _pair(t, q, mig);
        IChapelPair rewardPair = _pair(r, q, mig);
        IGangGradReward reward = IGangGradReward(address(pad));
        require(reward.gradClaimable(r, dev) == REWARD, "reward entitlement");
        uint256 before = IERC20(q).balanceOf(dev);
        vm.broadcast(pk);
        uint256 paid = reward.claimGradReward(r);
        require(paid == REWARD && IERC20(q).balanceOf(dev) - before == REWARD, "reward payout");
        console.log("QUOTED_PAIR", address(pair));
        console.log("REWARD_PAIR", address(rewardPair));
        console.log("REWARD_PAID", paid);
    }

    function _boost() internal {
        address t = vm.envAddress("QUOTED_TOKEN");
        address q = vm.envAddress("GANGSWAP_QUOTE");
        address mig = IGangSwapPad(address(pad)).gangSwapMigratorFor(q);
        IChapelBoost b = IChapelBoost(IOpenMigrator(mig).boost());
        (, uint64 lastStepAt,,, uint128 remaining) = b.boosts(t);
        if (remaining == 0) {
            console.log("BOOST_LEFT", uint256(0));
            console.log("BOOST_LAST_AT", lastStepAt);
            return;
        }
        (, bool ready) = b.nextStep(t);
        if (!ready) {
            console.log("BOOST_LEFT", remaining);
            console.log("BOOST_LAST_AT", lastStepAt);
            return;
        }
        address probe = vm.envOr("SWAP_PROBE", address(0));
        if (probe == address(0)) {
            vm.broadcast(pk);
            (uint256 quoteIn, uint256 burned) = b.step(t);
            require(quoteIn > 0 && burned > 0, "boost progress");
        } else {
            vm.broadcast(pk);
            ChapelSwapProbe(probe).stepIfReady(b, t);
        }
        (, lastStepAt,,, remaining) = b.boosts(t);
        console.log("BOOST_LEFT", remaining);
        console.log("BOOST_LAST_AT", lastStepAt);
    }

    function _poolSet() internal view returns (address t, address q, address mig, IChapelPair pair, IOpenV2Fees fees) {
        q = vm.envAddress("GANGSWAP_QUOTE");
        t = vm.envAddress("QUOTED_TOKEN");
        mig = IGangSwapPad(address(pad)).gangSwapMigratorFor(q);
        pair = _pair(t, q, mig);
        fees = IOpenV2Fees(IOpenFactory(IOpenMigrator(mig).factory()).fees());
    }

    function _window(bool closing) internal {
        (address t, address q, address mig, IChapelPair pair, IOpenV2Fees fees) = _poolSet();
        (, uint64 lastStepAt,,, uint128 left) = IOpenBoost(IOpenMigrator(mig).boost()).boosts(t);
        if (!closing) {
            require(left > 0 && lastStepAt > 0, "active boost");
            uint256 paid = _roundTrip(t, q, pair, fees);
            console.log("PLATFORM_QUOTE", paid);
            console.log("WINDOW_CLOSED", false);
            return;
        }
        require(left == 0 && block.timestamp >= uint256(lastStepAt) + fees.GRACE(), "window still open");
        uint256 accrued = pad.platformBucket().accruedQuote(q);
        uint256 expected = pair.feeAccrued() + fees.pendingPlatform();
        vm.broadcast(pk);
        fees.collect(address(pair));
        require(pad.platformBucket().accruedQuote(q) - accrued == expected, "platform share");
        require(fees.creatorFeeOf(t) == 0 && fees.windowClosed(t) == closing, "platform-only collection");
        console.log("PLATFORM_QUOTE", expected);
        console.log("WINDOW_CLOSED", closing);
    }

    function _creator() internal {
        (address t, address q,, IChapelPair pair, IOpenV2Fees fees) = _poolSet();
        require(fees.windowClosed(t) && fees.creatorFeeOf(t) == 0, "window closing collection");
        _roundTrip(t, q, pair, IOpenV2Fees(address(0)));
        uint256 gross = pair.feeAccrued();
        uint256 creatorShare = gross * 7 / 10;
        uint256 before = IERC20(q).balanceOf(dev);
        uint256 accrued = pad.platformBucket().accruedQuote(q);
        vm.broadcast(pk);
        uint256 paid = fees.claim(t, dev);
        require(paid == creatorShare && paid > 0 && IERC20(q).balanceOf(dev) - before == paid, "creator share");
        require(pad.platformBucket().accruedQuote(q) - accrued == gross - paid, "platform share");
        console.log("OUTER_GROSS_FEES", gross);
        console.log("CREATOR_PAID", paid);
    }

    function _roundTrip(address t, address q, IChapelPair pair, IOpenV2Fees fees)
        internal
        returns (uint256 platformPaid)
    {
        address router = vm.envAddress("GANGSWAP_ROUTER");
        uint256 amount = Pad3Module(payable(address(pad))).gradAmtOf(t) / 200;
        address previous = vm.envOr("SWAP_PROBE", address(0));
        bool clearRouter = IERC20(q).allowance(dev, router) > 0;
        SharedPlatformFeeBucket bucket = pad.platformBucket();
        vm.startBroadcast(pk);
        if (clearRouter) require(IERC20(q).approve(router, 0), "router allowance");
        ChapelSwapProbe probe = previous == address(0) ? new ChapelSwapProbe(dev) : ChapelSwapProbe(previous);
        require(IERC20(q).approve(address(probe), amount), "probe approve");
        uint256 quoteOut;
        (quoteOut, platformPaid) = probe.roundTrip(router, q, t, amount, pair, fees, bucket);
        vm.stopBroadcast();
        console.log("SWAP_PROBE", address(probe));
        console.log("BUY_QUOTE_IN", amount);
        console.log("SELL_QUOTE_OUT", quoteOut);
    }

    function _arena() internal {
        IGangArena a = IGangArena(address(pad));
        (bool open,,,, address factory) = a.arenaConfig();
        require(open && (a.isArenaCurator(dev) || pad.owner() == dev), "arena owner or curator");
        IGangArena.ArenaSideInput[] memory sides = new IGangArena.ArenaSideInput[](2);
        sides[0] = IGangArena.ArenaSideInput("Chapel Red", "CQR", "", "", dev, address(0));
        sides[1] = IGangArena.ArenaSideInput("Chapel Blue", "CQB", "", "", dev, address(0));
        IGangArena.ArenaParams memory params =
            IGangArena.ArenaParams(T.WBNB, address(0), TIER, 0, 2 minutes, 1 minutes, 3, 200, 0, 0, 0, ARENA_SEED);
        _requireRevert(
            address(a), abi.encodeCall(IGangArena.createArena, (sides, params)), IGangArena.BadArenaParams.selector
        );
        console.log("untaxed refused");
        params.buyTaxBps = 200;
        params.sellTaxBps = 200;
        bytes32 salt = keccak256(abi.encode("Chapel quote arena", a.arenaCount()));
        vm.startBroadcast(pk);
        sides[0].overflowModule = GangBuybackSplitterFactory(factory).create(10_000, salt, dev);
        sides[1].overflowModule = GangBuybackSplitterFactory(factory).create(10_000, keccak256(abi.encode(salt)), dev);
        (uint64 id, address[] memory tokens) = a.createArena{value: ARENA_SEED}(sides, params);
        IOpenWbnb(T.WBNB).deposit{value: ARENA_RED + ARENA_BLUE}();
        require(IERC20(T.WBNB).approve(address(pad), ARENA_RED + ARENA_BLUE), "arena approve");
        pad.buy(tokens[0], ARENA_RED, 0);
        pad.buy(tokens[1], ARENA_BLUE, 0);
        vm.stopBroadcast();
        for (uint256 i; i < 2; ++i) {
            require(GangBuybackSplitter(sides[i].overflowModule).token() == tokens[i], "splitter binding");
        }
        require(!a.canSettleArena(id) && a.getArena(id).lastScoreChangeAt != 0, "settlement before cutoff");
        console.log("ARENA_ID", id);
        console.log("ARENA_RED", tokens[0]);
        console.log("ARENA_BLUE", tokens[1]);
        console.log("ARENA_SPLITTER_RED", sides[0].overflowModule);
        console.log("ARENA_SPLITTER_BLUE", sides[1].overflowModule);
    }

    function _scheduleArena() internal {
        IGangArena a = IGangArena(address(pad));
        uint64 id = uint64(vm.envUint("ARENA_ID"));
        require(!a.canSettleArena(id) && a.getArena(id).lastScoreChangeAt != 0, "settlement before cutoff");
        _requireRevert(
            address(a),
            abi.encodeCall(IGangArena.scheduleArenaEnd, (id, uint32(9 minutes))),
            IGangArena.BadArenaParams.selector
        );
        console.log("nine-minute countdown refused");
        vm.broadcast(pk);
        a.scheduleArenaEnd(id, 10 minutes);
        console.log("ARENA_END_AT", a.getArena(id).endAt);
    }

    function _settleArena() internal {
        IGangArena a = IGangArena(address(pad));
        uint64 id = uint64(vm.envUint("ARENA_ID"));
        require(a.canSettleArena(id), "arena still active");
        address red = a.getArenaSides(id)[0].token;
        vm.broadcast(pk);
        a.settleArena(id);
        require(!a.canSettleArena(id) && a.getArena(id).winner == red, "arena settlement");
        console.log("ARENA_WINNER", red);
    }
}
