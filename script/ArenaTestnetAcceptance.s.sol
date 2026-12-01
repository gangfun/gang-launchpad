// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {GangLaunchpad3} from "../src/gang/GangLaunchpad3.sol";
import {GangBuybackSplitter} from "../src/gang/GangBuybackSplitter.sol";
import {GangBuybackSplitterFactory} from "../src/gang/GangBuybackSplitterFactory.sol";
import {IGangArena} from "../src/gang/interfaces/IGangArena.sol";
import {IGangAgentWindow} from "../src/gang/interfaces/IGangAgentWindow.sol";

interface IArenaAcceptWBNB {
    function deposit() external payable;
}

/// @dev Non-agent trader contract owned by deployer to test post-window human battle + 30% loser refund.
contract ArenaTestTrader {
    address public immutable owner;

    constructor() {
        owner = msg.sender;
    }

    receive() external payable {}

    function buy(GangLaunchpad3 pad, IERC20 wbnb, address token, uint256 amt) external returns (uint256) {
        require(msg.sender == owner, "owner");
        wbnb.approve(address(pad), amt);
        return pad.buy(token, amt, 0);
    }

    function sell(GangLaunchpad3 pad, address token, uint256 tokAmt) external returns (uint256) {
        require(msg.sender == owner, "owner");
        IERC20(token).approve(address(pad), tokAmt);
        return pad.sell(token, tokAmt, 0);
    }

    function claimRefund(address pad, address loserToken) external returns (uint256) {
        require(msg.sender == owner, "owner");
        uint256 bal = IERC20(loserToken).balanceOf(address(this));
        IERC20(loserToken).approve(pad, bal);
        return IGangArena(pad).claimLoserRefund(loserToken);
    }

    function sweep(IERC20 wbnb, address payable to) external {
        require(msg.sender == owner, "owner");
        uint256 w = wbnb.balanceOf(address(this));
        if (w > 0) wbnb.transfer(to, w);
        if (address(this).balance > 0) {
            (bool ok,) = to.call{value: address(this).balance}("");
            require(ok, "sweep");
        }
    }
}

/// @title ArenaTestnetAcceptance — end-to-end BSC testnet (chain 97) acceptance of Pad3ArenaModule
/// @notice Three-phase run on BSC testnet (30-minute minimum battle duration):
///         PHASE=1: clones two 100% GangBuybackSplitters, creates a 1v1 Red vs Blue Arena (30m duration, 1m Agent
///                  window, 2% deserter fee, 2%/2% tax, 0.04 BNB seed), deploys an ArenaTestTrader, and logs
///                  ARENA_ID / RED / BLUE / TRADER / OPEN_AT / END_AT.
///         PHASE=2 (run after 1m OPEN_AT, before END_AT): trader buys Red (0.06 BNB) and Blue (0.04 BNB), sells half
///                  of Blue to verify 2% deserter fee accrues to Blue's bonusPool and `trySell` matches net output.
///         PHASE=3 (run at or after END_AT): calls `settleArena(ARENA_ID)`, verifies Red wins & unlocks as normal
///                  curve (with loot tokens burned to 0xdead), verifies Blue is frozen (`canTradeCurve == false`),
///                  claims Blue's 30% BNB refund, and sweeps funds back to deployer.
/// @dev TESTNET ONLY (chainId == 97).
///      Env: DEPLOYER_PRIVATE_KEY, GANG_PAD3, BUYBACK_FACTORY, PHASE (1|2|3);
///      PHASE=2/3 also require ARENA_ID and TRADER.
contract ArenaTestnetAcceptance is Script {
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;
    uint256 internal constant SEED_BNB = 0.04 ether;

    error Check(string what);

    function run() external {
        require(block.chainid == 97, "testnet only");
        uint256 phase = vm.envUint("PHASE");
        if (phase == 1) _phase1();
        else if (phase == 2) _phase2();
        else if (phase == 3) _phase3();
        else revert Check("PHASE must be 1, 2, or 3");
    }

    function _phase1() internal {
        uint256 pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address dev = vm.addr(pk);
        GangLaunchpad3 pad = GangLaunchpad3(payable(vm.envAddress("GANG_PAD3")));
        GangBuybackSplitterFactory bbFactory = GangBuybackSplitterFactory(vm.envAddress("BUYBACK_FACTORY"));
        IGangArena arena = IGangArena(address(pad));

        (bool open,,,,) = arena.arenaConfig();
        if (!open) revert Check("arena not open: call setArenaOpen(true, ...) first");

        vm.startBroadcast(pk);
        bytes32 sRed = keccak256(abi.encode("arena-acc-red", block.number, block.timestamp));
        bytes32 sBlue = keccak256(abi.encode("arena-acc-blue", block.number, block.timestamp));
        address bbRed = bbFactory.create(10_000, sRed, dev);
        address bbBlue = bbFactory.create(10_000, sBlue, dev);

        IGangArena.ArenaSideInput[] memory sides = new IGangArena.ArenaSideInput[](2);
        sides[0] = IGangArena.ArenaSideInput({
            name: "Arena Red Test", symbol: "ARED", logoURI: "", metaURI: "", captain: dev, overflowModule: bbRed
        });
        sides[1] = IGangArena.ArenaSideInput({
            name: "Arena Blue Test", symbol: "ABLU", logoURI: "", metaURI: "", captain: dev, overflowModule: bbBlue
        });

        IGangArena.ArenaParams memory params = IGangArena.ArenaParams({
            quote: pad.wbnb(),
            refPool: address(0),
            gradBnb: 6 ether,
            duration: 30 minutes,
            overtimeWindow: 5 minutes,
            overtimeStep: 3 minutes,
            maxOvertimes: 3,
            deserterFeeBps: 200,
            agentWindowMinutes: 1,
            buyTaxBps: 200,
            sellTaxBps: 200,
            seedAmount: SEED_BNB
        });

        (uint64 aid, address[] memory toks) = arena.createArena{value: SEED_BNB}(sides, params);
        ArenaTestTrader trader = new ArenaTestTrader();
        vm.stopBroadcast();

        if (GangBuybackSplitter(bbRed).token() != toks[0]) revert Check("bbRed not bound");
        if (GangBuybackSplitter(bbBlue).token() != toks[1]) revert Check("bbBlue not bound");

        IGangArena.ArenaView memory av = arena.getArena(aid);
        console.log("ARENA_ID ", aid);
        console.log("RED      ", toks[0]);
        console.log("BLUE     ", toks[1]);
        console.log("TRADER   ", address(trader));
        console.log("OPEN_AT  ", IGangAgentWindow(address(pad)).agentOpenAt(toks[0]));
        console.log("END_AT   ", av.endAt);
        console.log("ok: phase 1 (1v1 arena created with 100% buyback splitters + 0.04 BNB seed)");
    }

    function _phase2() internal {
        uint256 pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        GangLaunchpad3 pad = GangLaunchpad3(payable(vm.envAddress("GANG_PAD3")));
        IGangArena arena = IGangArena(address(pad));
        uint64 aid = uint64(vm.envUint("ARENA_ID"));
        ArenaTestTrader trader = ArenaTestTrader(payable(vm.envAddress("TRADER")));

        IGangArena.SideView[] memory sides = arena.getArenaSides(aid);
        address red = sides[0].token;
        address blue = sides[1].token;
        if (!IGangAgentWindow(address(pad)).agentWindowOpen(red)) revert Check("wait until 1m OPEN_AT");

        IERC20 wbnb = IERC20(pad.wbnb());
        vm.startBroadcast(pk);
        IArenaAcceptWBNB(address(wbnb)).deposit{value: 0.1 ether}();
        wbnb.transfer(address(trader), 0.1 ether);
        trader.buy(pad, wbnb, red, 0.06 ether);
        uint256 blueToks = trader.buy(pad, wbnb, blue, 0.04 ether);
        (,, uint256 quotedOut,) = pad.trySell(blue, blueToks / 2);
        uint256 actualOut = trader.sell(pad, blue, blueToks / 2);
        vm.stopBroadcast();

        if (actualOut != quotedOut) revert Check("trySell != actual sell (deserter fee)");
        IGangArena.SideView[] memory afterSides = arena.getArenaSides(aid);
        if (afterSides[1].bonusPool <= SEED_BNB / 2) revert Check("deserter fee did not accrue");

        console.log("RED_SCORE ", afterSides[0].score);
        console.log("BLUE_SCORE", afterSides[1].score);
        console.log("BLUE_BONUS", afterSides[1].bonusPool);
        console.log("ok: phase 2 (battle trades & 2% deserter fee verified; wait until END_AT for phase 3)");
    }

    function _phase3() internal {
        uint256 pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address dev = vm.addr(pk);
        GangLaunchpad3 pad = GangLaunchpad3(payable(vm.envAddress("GANG_PAD3")));
        IGangArena arena = IGangArena(address(pad));
        uint64 aid = uint64(vm.envUint("ARENA_ID"));
        ArenaTestTrader trader = ArenaTestTrader(payable(vm.envAddress("TRADER")));

        if (!arena.canSettleArena(aid)) revert Check("arena not settleable yet; wait until END_AT");
        IGangArena.SideView[] memory sides = arena.getArenaSides(aid);
        address red = sides[0].token;
        address blue = sides[1].token;

        vm.startBroadcast(pk);
        arena.settleArena(aid);
        uint256 refundPaid = trader.claimRefund(address(pad), blue);
        trader.sweep(IERC20(pad.wbnb()), payable(dev));
        vm.stopBroadcast();

        IGangArena.ArenaView memory av = arena.getArena(aid);
        if (av.state != 2 || av.winner != red) revert Check("expected Red winner settled");
        if (IERC20(red).balanceOf(DEAD) == 0) revert Check("loot burn to 0xdead missing");
        if (!IGangAgentWindow(address(pad)).canTradeCurve(red, address(trader))) revert Check("winner should unlock");
        if (IGangAgentWindow(address(pad)).canTradeCurve(blue, address(trader))) {
            revert Check("loser should stay frozen");
        }
        if (refundPaid == 0) revert Check("loser refund == 0");

        console.log("WINNER       ", av.winner);
        console.log("RED_BURNED   ", IERC20(red).balanceOf(DEAD));
        console.log("REFUND_PAID  ", refundPaid);
        console.log("ok: phase 3 (settled, loot burned, winner unlocked, loser 30% BNB refund claimed)");
    }

    function report() external view {
        GangLaunchpad3 pad = GangLaunchpad3(payable(vm.envAddress("GANG_PAD3")));
        IGangArena arena = IGangArena(address(pad));
        uint64 aid = uint64(vm.envUint("ARENA_ID"));
        IGangArena.ArenaView memory av = arena.getArena(aid);
        IGangArena.SideView[] memory sides = arena.getArenaSides(aid);
        console.log("arena / state ", av.id, av.state);
        console.log("endAt / OT    ", av.endAt, av.overtimeUsed);
        console.log("leader/winner ", av.leader, av.winner);
        console.log("canSettle     ", arena.canSettleArena(aid));
        for (uint256 i; i < sides.length; i++) {
            console.log("  side token  ", sides[i].token);
            console.log("  score/bonus ", sides[i].score, sides[i].bonusPool);
            console.log("  refundRem   ", sides[i].loserRefundRemaining);
        }
    }
}
