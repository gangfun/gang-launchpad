// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {GangFixture} from "../utils/GangFixture.sol";
import {GangLaunchpad} from "../../src/gang/GangLaunchpad.sol";
import {GangLaunchpad3} from "../../src/gang/GangLaunchpad3.sol";
import {GangHandlerAdmin} from "../../src/gang/GangHandlerAdmin.sol";
import {GangBuybackSplitter} from "../../src/gang/GangBuybackSplitter.sol";
import {GangBuybackSplitterFactory} from "../../src/gang/GangBuybackSplitterFactory.sol";
import {GangPreGateVault} from "../../src/gang/GangPreGateVault.sol";
import {Pad3Module} from "../../src/gang/Pad3Module.sol";
import {Pad3ArenaStore} from "../../src/gang/Pad3ArenaStore.sol";
import {IGangArena} from "../../src/gang/interfaces/IGangArena.sol";
import {IGangAgentWindow} from "../../src/gang/interfaces/IGangAgentWindow.sol";
import {IGangLaunchpad} from "../../src/gang/interfaces/IGangLaunchpad.sol";
import {IGangLaunchpad3} from "../../src/gang/interfaces/IGangLaunchpad3.sol";

/// @dev Contract holder that rejects native BNB (verifies WBNB fallback on `claimLoserRefund`).
contract ArenaRejectBnbHolder {
    function approveAndClaim(address pad, address loserToken) external returns (uint256) {
        uint256 bal = IERC20(loserToken).balanceOf(address(this));
        IERC20(loserToken).approve(pad, bal);
        return IGangArena(pad).claimLoserRefund(loserToken);
    }
}

contract Pad3ArenaTest is GangFixture {
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    address keeper = makeAddr("keeper");
    address seedVault = makeAddr("seed_vault");
    address curator;
    address agentA;
    address agentB;
    address humanA = makeAddr("human_a");
    address humanB = makeAddr("human_b");

    GangHandlerAdmin handlerAdmin;
    GangBuybackSplitterFactory bbFactory;

    function _newPad() internal override returns (GangLaunchpad) {
        return _newPad3();
    }

    function setUp() public {
        _deployGang(keeper);
        curator = _newAgent();
        agentA = _newAgent();
        agentB = _newAgent();

        vm.startPrank(owner);
        handlerAdmin = new GangHandlerAdmin(owner, address(handler));
        handler.transferOwnership(address(handlerAdmin));
        handlerAdmin.exec(abi.encodeWithSignature("acceptOwnership()"));

        bbFactory = new GangBuybackSplitterFactory(address(pad), address(handlerAdmin));
        handlerAdmin.setFactory(address(bbFactory), true);

        IGangArena(address(pad)).setArenaDeps(seedVault, address(handlerAdmin), address(bbFactory));
        IGangArena(address(pad)).setArenaCurator(curator, true);
        IGangArena(address(pad)).setArenaOpen(true, false);
        vm.stopPrank();
    }

    function _makeSplitter(address who, bytes32 salt) internal returns (address) {
        vm.prank(who);
        return bbFactory.create(10_000, salt, who);
    }

    function _defaultParams(uint256 seedAmount, uint16 agentWindowMinutes, bool taxed)
        internal
        view
        returns (IGangArena.ArenaParams memory)
    {
        return IGangArena.ArenaParams({
            quote: address(wbnb),
            refPool: address(0),
            gradBnb: 6 ether,
            duration: 2 hours,
            overtimeWindow: 5 minutes,
            overtimeStep: 3 minutes,
            maxOvertimes: 3,
            deserterFeeBps: 200,
            agentWindowMinutes: agentWindowMinutes,
            buyTaxBps: taxed ? 200 : 0,
            sellTaxBps: taxed ? 200 : 0,
            seedAmount: seedAmount
        });
    }

    function _create1v1(uint256 seedAmount, uint16 agentWindowMinutes, bool taxed, bytes32 saltBase)
        internal
        returns (uint64 aid, address red, address blue, address bbRed, address bbBlue)
    {
        if (taxed) {
            bbRed = _makeSplitter(curator, keccak256(abi.encode(saltBase, "red")));
            bbBlue = _makeSplitter(curator, keccak256(abi.encode(saltBase, "blue")));
        }
        IGangArena.ArenaSideInput[] memory sides = new IGangArena.ArenaSideInput[](2);
        sides[0] = IGangArena.ArenaSideInput({
            name: "DeepSeek Red",
            symbol: "DSR",
            logoURI: "https://gang.fun/red.png",
            metaURI: "ipfs://red",
            captain: agentA,
            overflowModule: bbRed
        });
        sides[1] = IGangArena.ArenaSideInput({
            name: "Claude Blue",
            symbol: "CLB",
            logoURI: "https://gang.fun/blue.png",
            metaURI: "ipfs://blue",
            captain: agentB,
            overflowModule: bbBlue
        });

        vm.deal(curator, seedAmount);
        vm.prank(curator);
        address[] memory toks;
        (aid, toks) = IGangArena(address(pad)).createArena{value: seedAmount}(
            sides, _defaultParams(seedAmount, agentWindowMinutes, taxed)
        );
        red = toks[0];
        blue = toks[1];
    }

    function _buyCurve(address who, address tok, uint256 bnbAmt) internal returns (uint256 tokensOut) {
        vm.deal(who, bnbAmt);
        vm.startPrank(who);
        wbnb.deposit{value: bnbAmt}();
        wbnb.approve(address(pad), bnbAmt);
        tokensOut = pad.buy(tok, bnbAmt, 0);
        vm.stopPrank();
    }

    function _sellCurve(address who, address tok, uint256 tokAmt) internal returns (uint256 quoteOut) {
        vm.startPrank(who);
        IERC20(tok).approve(address(pad), tokAmt);
        quoteOut = pad.sell(tok, tokAmt, 0);
        vm.stopPrank();
    }

    function test_erc7201_slot_and_admin_wiring() public {
        bytes32 expected =
            bytes32(uint256(keccak256(abi.encode(uint256(keccak256("gang.pad3.arena")) - 1))) & ~uint256(0xff));
        assertEq(Pad3ArenaStore.SLOT, expected, "ERC-7201 slot mismatch");

        address m = GangLaunchpad3(payable(address(pad))).module();
        assertTrue(Pad3Module(payable(m)).arenaModule() != address(0));

        (bool open, bool perm, address sv, address ha, address bf) = IGangArena(address(pad)).arenaConfig();
        assertTrue(open);
        assertFalse(perm);
        assertEq(sv, seedVault);
        assertEq(ha, address(handlerAdmin));
        assertEq(bf, address(bbFactory));
        assertTrue(IGangArena(address(pad)).isArenaCurator(curator));

        // Non-curator rejected while permissionless == false
        IGangArena.ArenaSideInput[] memory sides = new IGangArena.ArenaSideInput[](2);
        sides[0] = IGangArena.ArenaSideInput("A", "A", "l", "m", agentA, address(0));
        sides[1] = IGangArena.ArenaSideInput("B", "B", "l", "m", agentB, address(0));
        vm.prank(agentA);
        vm.expectRevert(IGangArena.NotArenaCurator.selector);
        IGangArena(address(pad)).createArena(sides, _defaultParams(0, 0, false));
    }

    function test_full_battle_deserter_fee_overtime_loot_grad_and_overflow_buyback() public {
        (uint64 aid, address red, address blue, address bbRed,) = _create1v1(0.4 ether, 5, true, "battle1");
        assertEq(aid, 1);
        assertEq(IGangArena(address(pad)).arenaOfToken(red), 1);
        assertEq(IGangArena(address(pad)).arenaOfToken(blue), 1);
        assertEq(GangBuybackSplitter(bbRed).token(), red);

        // GangPreGateVault refuses Arena tokens so humans never trap funds on a losing side
        GangPreGateVault preGate = new GangPreGateVault(address(pad), keeper);
        vm.deal(humanA, 1 ether);
        vm.prank(humanA);
        vm.expectRevert(GangPreGateVault.ArenaNotSupported.selector);
        preGate.depositBnb{value: 0.2 ether}(red);

        // Inside 5m Agent window: non-agent human blocked, agents trade freely (using multiple agents under 1% cap)
        vm.deal(humanA, 1 ether);
        vm.startPrank(humanA);
        wbnb.deposit{value: 0.5 ether}();
        wbnb.approve(address(pad), 0.5 ether);
        vm.expectRevert(IGangLaunchpad.NotAgent.selector);
        pad.buy(red, 0.5 ether, 0);
        vm.stopPrank();

        _buyCurve(agentA, red, 0.1 ether);
        uint256 agentBBlue = _buyCurve(agentB, blue, 0.1 ether);

        // Verify trySell matches exact sell output including 2% deserter fee
        (,, uint256 qFunds,) = GangLaunchpad3(payable(address(pad))).trySell(blue, agentBBlue / 2);
        uint256 gotSell = _sellCurve(agentB, blue, agentBBlue / 2);
        assertEq(gotSell, qFunds, "trySell must include deserter fee");
        IGangArena.SideView[] memory sAfterSell = IGangArena(address(pad)).getArenaSides(aid);
        assertGt(sAfterSell[1].bonusPool, 0.2 ether, "deserter fee accrued into blue bonusPool");

        // Warp past 5m Agent window -> regular humans (no Agent ID, no 1% cap) battle head-to-head!
        IGangArena.ArenaView memory av0 = IGangArena(address(pad)).getArena(aid);
        vm.warp(av0.startAt + 6 minutes);
        _buyCurve(humanA, red, 4.5 ether); // Red leads ~4.8 BNB
        _buyCurve(humanB, blue, 4.0 ether); // Blue trails ~4.25 BNB

        // Warp into final 5 minutes (endAt - 2 min) -> test overtime triggers up to maxOvertimes (3)
        vm.warp(av0.endAt - 2 minutes);
        _buyCurve(humanB, blue, 1.0 ether); // Blue overtakes Red -> OT 1/3 (+3m)
        IGangArena.ArenaView memory av1 = IGangArena(address(pad)).getArena(aid);
        assertEq(av1.overtimeUsed, 1);
        assertEq(av1.endAt, av0.endAt + 3 minutes);
        assertEq(av1.leader, blue);

        vm.warp(av1.endAt - 1 minutes);
        _buyCurve(humanA, red, 1.0 ether); // Red retakes lead -> OT 2/3 (+3m)
        IGangArena.ArenaView memory av2 = IGangArena(address(pad)).getArena(aid);
        assertEq(av2.overtimeUsed, 2);
        assertEq(av2.leader, red);

        vm.warp(av2.endAt - 1 minutes);
        _buyCurve(humanB, blue, 0.7 ether); // Blue retakes lead -> OT 3/3 (+3m)
        IGangArena.ArenaView memory av3 = IGangArena(address(pad)).getArena(aid);
        assertEq(av3.overtimeUsed, 3);
        assertEq(av3.leader, blue);

        // One more overtake by Red -> NO 4th overtime (capped at 3)
        vm.warp(av3.endAt - 30 seconds);
        _buyCurve(humanA, red, 0.4 ether); // Red leads (~5.98 BNB realQuote + 0.2 bonus), still < 6 BNB grad
        IGangArena.ArenaView memory av4 = IGangArena(address(pad)).getArena(aid);
        assertEq(av4.overtimeUsed, 3);
        assertEq(av4.endAt, av3.endAt);
        assertEq(av4.leader, red);
        assertFalse(_graduated(red));

        // Warp to endAt -> trades freeze, tryBuy/trySell return 0, canSettleArena == true
        vm.warp(av4.endAt);
        assertTrue(IGangArena(address(pad)).canSettleArena(aid));
        (,, uint256 qb,,,,,) = GangLaunchpad3(payable(address(pad))).tryBuy(red, humanA, 0, 0.1 ether);
        (,, uint256 qs,) = GangLaunchpad3(payable(address(pad))).trySell(blue, 1 ether);
        assertEq(qb, 0);
        assertEq(qs, 0);

        vm.deal(humanA, 0.1 ether);
        vm.startPrank(humanA);
        wbnb.deposit{value: 0.1 ether}();
        wbnb.approve(address(pad), 0.1 ether);
        vm.expectRevert(IGangArena.ArenaEnded.selector);
        pad.buy(red, 0.1 ether, 0);
        vm.stopPrank();

        // Settle Arena (permissionless) -> Red gets 60% of Blue + Red bonus -> graduates Red -> overflow to bbRed!
        uint256 seedBefore = wbnb.balanceOf(seedVault);
        uint256 bucketBefore = bucket.accruedQuote(address(wbnb));
        vm.prank(keeper);
        IGangArena(address(pad)).settleArena(aid);

        IGangArena.ArenaView memory settled = IGangArena(address(pad)).getArena(aid);
        assertEq(settled.state, Pad3ArenaStore.STATE_SETTLED);
        assertEq(settled.winner, red);
        assertTrue(_graduated(red), "Red must graduate from loot rocket");
        assertGt(IERC20(red).balanceOf(DEAD), 0, "Loot curve buy tokens burned to 0xdead");
        assertGt(GangBuybackSplitter(bbRed).buybackLeft(), 2 ether, "Overflow routed to 100% buyback splitter");
        assertGt(wbnb.balanceOf(seedVault), seedBefore, "5% eco sent to seedVault");
        assertGt(bucket.accruedQuote(address(wbnb)), bucketBefore, "5% eco notified to platformBucket");

        // Blue loser permanently frozen; humanB & agentB claim 30% native BNB refund burning Blue tokens to 0xdead
        (uint256 bBal, uint256 bRef) = IGangArena(address(pad)).previewLoserRefund(blue, humanB);
        assertGt(bBal, 0);
        assertGt(bRef, 1 ether);

        uint256 bNative0 = humanB.balance;
        vm.startPrank(humanB);
        IERC20(blue).approve(address(pad), bBal);
        uint256 paidB = IGangArena(address(pad)).claimLoserRefund(blue);
        vm.stopPrank();
        assertEq(paidB, bRef);
        assertEq(humanB.balance - bNative0, bRef);
        assertEq(IERC20(blue).balanceOf(humanB), 0);
        assertEq(IERC20(blue).balanceOf(DEAD), bBal);

        // AgentB also claims their pro-rata share
        (uint256 aBal, uint256 aRef) = IGangArena(address(pad)).previewLoserRefund(blue, agentB);
        vm.startPrank(agentB);
        IERC20(blue).approve(address(pad), aBal);
        uint256 paidA = IGangArena(address(pad)).claimLoserRefund(blue);
        vm.stopPrank();
        assertEq(paidA, aRef);

        // Loser refund remaining is at most 1 wei rounding dust
        IGangArena.SideView[] memory sFinal = IGangArena(address(pad)).getArenaSides(aid);
        assertLe(sFinal[1].loserRefundRemaining, 2);
    }

    function test_early_ko_freezes_losers_and_routes_all_loot_to_buyback_splitter() public {
        (uint64 aid, address red, address blue, address bbRed,) = _create1v1(0, 1, true, "ko");
        IGangArena.ArenaView memory av0 = IGangArena(address(pad)).getArena(aid);
        vm.warp(av0.startAt + 2 minutes);

        _buyCurve(humanB, blue, 3 ether);
        // Red blasts straight past 6 BNB graduation target -> instant KO!
        _buyCurve(humanA, red, 6.2 ether);
        assertTrue(_graduated(red));

        IGangArena.ArenaView memory avKO = IGangArena(address(pad)).getArena(aid);
        assertTrue(avKO.koTriggered);
        assertEq(avKO.winner, red);
        assertTrue(IGangArena(address(pad)).canSettleArena(aid));

        // Blue immediately frozen before countdown ends
        vm.deal(humanB, 0.5 ether);
        vm.startPrank(humanB);
        wbnb.deposit{value: 0.5 ether}();
        wbnb.approve(address(pad), 0.5 ether);
        vm.expectRevert(IGangArena.ArenaEnded.selector);
        pad.buy(blue, 0.5 ether, 0);
        vm.stopPrank();

        // Settle right away -> 100% of Blue's 60% loot goes into bbRed (no AMM sandwich!)
        IGangArena(address(pad)).settleArena(aid);
        assertApproxEqRel(GangBuybackSplitter(bbRed).buybackLeft(), (3 ether * 99 / 100) * 60 / 100, 0.001e18);

        // Blue holder claims 30% BNB refund
        (uint256 bal, uint256 est) = IGangArena(address(pad)).previewLoserRefund(blue, humanB);
        uint256 b0 = humanB.balance;
        vm.startPrank(humanB);
        IERC20(blue).approve(address(pad), bal);
        IGangArena(address(pad)).claimLoserRefund(blue);
        vm.stopPrank();
        assertEq(humanB.balance - b0, est);
    }

    function test_winner_below_grad_unlocks_as_normal_open_curve() public {
        (uint64 aid, address red, address blue,,) = _create1v1(0, 1, false, "unlock");
        IGangArena.ArenaView memory av0 = IGangArena(address(pad)).getArena(aid);
        vm.warp(av0.startAt + 2 minutes);

        uint256 redToks = _buyCurve(humanA, red, 1.5 ether);
        _buyCurve(humanB, blue, 1.0 ether);

        vm.warp(av0.endAt);
        IGangArena(address(pad)).settleArena(aid);

        // Red received Blue's 60% loot (~0.594 BNB) burned to 0xdead, still below 6 BNB grad
        assertFalse(_graduated(red));
        assertGt(IERC20(red).balanceOf(DEAD), 0);

        // Red is now unlocked as a normal open curve (0% deserter fee on sell, and can buy to graduate!)
        (,, uint256 qFunds,) = GangLaunchpad3(payable(address(pad))).trySell(red, redToks / 4);
        uint256 soldOut = _sellCurve(humanA, red, redToks / 4);
        assertEq(soldOut, qFunds);

        _buyCurve(humanA, red, 6 ether);
        assertTrue(_graduated(red), "Winner continues on normal curve and graduates");
    }

    function test_zero_volume_and_zero_sold_loser_edge_cases() public {
        // 1) Completely 0-volume arena settles cleanly with winner == address(0)
        (uint64 aid1, address r1, address b1,,) = _create1v1(0, 0, false, "zero");
        vm.warp(IGangArena(address(pad)).getArena(aid1).endAt);
        IGangArena(address(pad)).settleArena(aid1);
        IGangArena.ArenaView memory v1 = IGangArena(address(pad)).getArena(aid1);
        assertEq(v1.state, Pad3ArenaStore.STATE_SETTLED);
        assertEq(v1.winner, address(0));
        // Both sides frozen
        vm.deal(agentA, 0.2 ether);
        vm.startPrank(agentA);
        wbnb.deposit{value: 0.2 ether}();
        wbnb.approve(address(pad), 0.2 ether);
        vm.expectRevert(IGangArena.ArenaEnded.selector);
        pad.buy(r1, 0.2 ether, 0);
        vm.expectRevert(IGangArena.ArenaEnded.selector);
        pad.buy(b1, 0.2 ether, 0);
        vm.stopPrank();

        // 2) Seeded arena where only Red has buys (Blue sold == 0, bonus == 0.5 BNB): 0% trapped in refundPool!
        (uint64 aid2, address r2, address b2,,) = _create1v1(1 ether, 1, false, "onesided");
        vm.warp(IGangArena(address(pad)).getArena(aid2).startAt + 2 minutes);
        _buyCurve(humanA, r2, 1 ether);
        vm.warp(IGangArena(address(pad)).getArena(aid2).endAt);
        IGangArena(address(pad)).settleArena(aid2);

        IGangArena.SideView[] memory s2 = IGangArena(address(pad)).getArenaSides(aid2);
        assertEq(s2[1].loserRefundPool, 0, "No refund trapped when loser sold == 0");
        assertEq(s2[1].bonusPool, 0);
        assertGt(IERC20(r2).balanceOf(DEAD), 0, "Blue seed + Red seed pumped into Red burn");
        assertEq(b2, s2[1].token);
    }

    function test_compromised_buyback_bps_falls_back_to_seed_vault() public {
        (uint64 aid, address red, address blue, address bbRed,) = _create1v1(0, 1, true, "compromise");
        IGangArena.ArenaView memory av0 = IGangArena(address(pad)).getArena(aid);
        vm.warp(av0.startAt + 2 minutes);
        _buyCurve(humanB, blue, 3 ether);
        _buyCurve(humanA, red, 6.2 ether); // KO!

        // Curator maliciously proposes cutting buybackBps to 0%, waits 3 days before anyone settles, and applies it
        vm.prank(curator);
        GangBuybackSplitter(bbRed).setBuybackBps(0);
        vm.warp(block.timestamp + 3 days + 1);
        GangBuybackSplitter(bbRed).applyBuybackBps();
        assertEq(GangBuybackSplitter(bbRed).buybackBps(), 0);

        uint256 seedBefore = wbnb.balanceOf(seedVault);
        IGangArena(address(pad)).settleArena(aid);
        // Overflow did NOT go to compromised splitter — went safely to seedVault!
        assertEq(GangBuybackSplitter(bbRed).buybackLeft(), 0);
        assertEq(wbnb.balanceOf(bbRed), 0);
        assertGt(wbnb.balanceOf(seedVault) - seedBefore, 1.5 ether);
    }

    function test_reject_bnb_contract_loser_receives_wbnb_fallback() public {
        (uint64 aid, address red, address blue,,) = _create1v1(0, 1, false, "fallback");
        IGangArena.ArenaView memory av0 = IGangArena(address(pad)).getArena(aid);
        vm.warp(av0.startAt + 2 minutes);

        ArenaRejectBnbHolder holder = new ArenaRejectBnbHolder();
        _buyCurve(humanA, red, 2 ether);
        _buyCurve(address(holder), blue, 1 ether);

        vm.warp(av0.endAt);
        IGangArena(address(pad)).settleArena(aid);

        uint256 paid = holder.approveAndClaim(address(pad), blue);
        assertGt(paid, 0.25 ether);
        assertEq(wbnb.balanceOf(address(holder)), paid);
    }

    function test_seeded_zero_volume_and_all_sold_out_refund_bonus_to_seed_vault() public {
        // 1) Seeded 1 BNB with zero trades -> winner == address(0), 100% seed swept to seedVault (not burned to sides[0])
        (uint64 aid1, address r1, address b1,,) = _create1v1(1 ether, 1, false, "seed0vol");
        vm.warp(IGangArena(address(pad)).getArena(aid1).endAt);
        uint256 seed0 = wbnb.balanceOf(seedVault);
        IGangArena(address(pad)).settleArena(aid1);
        IGangArena.ArenaView memory v1 = IGangArena(address(pad)).getArena(aid1);
        assertEq(v1.winner, address(0));
        assertEq(wbnb.balanceOf(seedVault) - seed0, 1 ether);
        assertEq(IERC20(r1).balanceOf(DEAD), 0);
        assertEq(IERC20(b1).balanceOf(DEAD), 0);

        // 2) Buy then 100% sell out (sold == 0 on all sides, deserter fee left in bonusPool) -> winner == 0, swept!
        (uint64 aid2, address r2,,,) = _create1v1(0, 1, false, "soldout");
        IGangArena.ArenaView memory av2 = IGangArena(address(pad)).getArena(aid2);
        vm.warp(av2.startAt + 2 minutes);
        uint256 bought = _buyCurve(humanA, r2, 1 ether);
        _sellCurve(humanA, r2, bought);
        IGangArena.SideView[] memory mid = IGangArena(address(pad)).getArenaSides(aid2);
        assertGt(mid[0].bonusPool, 0, "deserter fee accrued");

        vm.warp(av2.endAt);
        uint256 seed1 = wbnb.balanceOf(seedVault);
        IGangArena(address(pad)).settleArena(aid2);
        assertEq(IGangArena(address(pad)).getArena(aid2).winner, address(0));
        assertEq(wbnb.balanceOf(seedVault) - seed1, mid[0].bonusPool, "deserter fee swept cleanly");
    }

    function test_can_trade_curve_reflects_arena_freeze_and_winner_unlock() public {
        (uint64 aid, address red, address blue,,) = _create1v1(0, 1, false, "cantrade");
        IGangArena.ArenaView memory av0 = IGangArena(address(pad)).getArena(aid);
        vm.warp(av0.startAt + 2 minutes);
        assertTrue(IGangAgentWindow(address(pad)).canTradeCurve(red, humanA));
        assertTrue(IGangAgentWindow(address(pad)).canTradeCurve(blue, humanB));

        _buyCurve(humanA, red, 1.5 ether);
        _buyCurve(humanB, blue, 1.0 ether);

        // At endAt before settlement: both frozen -> canTradeCurve == false
        vm.warp(av0.endAt);
        assertFalse(IGangAgentWindow(address(pad)).canTradeCurve(red, humanA));
        assertFalse(IGangAgentWindow(address(pad)).canTradeCurve(blue, humanB));

        // After settlement: ungraduated winner unlocked (true), loser stays frozen (false)
        IGangArena(address(pad)).settleArena(aid);
        assertTrue(IGangAgentWindow(address(pad)).canTradeCurve(red, humanA));
        assertFalse(IGangAgentWindow(address(pad)).canTradeCurve(blue, humanB));
    }

    function test_param_guards_window_lt_duration_and_even_seed_and_seed_vault_not_pad() public {
        vm.prank(owner);
        vm.expectRevert(IGangLaunchpad.ZeroAddress.selector);
        IGangArena(address(pad)).setArenaDeps(address(pad), address(handlerAdmin), address(bbFactory));

        IGangArena.ArenaSideInput[] memory sides = new IGangArena.ArenaSideInput[](2);
        sides[0] = IGangArena.ArenaSideInput("A", "A", "l", "m", agentA, address(0));
        sides[1] = IGangArena.ArenaSideInput("B", "B", "l", "m", agentB, address(0));

        // agentWindowMinutes (60m) >= duration (30m) -> BadArenaParams
        IGangArena.ArenaParams memory badWin = _defaultParams(0, 60, false);
        badWin.duration = 30 minutes;
        vm.prank(curator);
        vm.expectRevert(IGangArena.BadArenaParams.selector);
        IGangArena(address(pad)).createArena(sides, badWin);

        // Indivisible seedAmount (3 wei across 2 sides) -> BadArenaParams
        IGangArena.ArenaParams memory badSeed = _defaultParams(3, 0, false);
        vm.deal(curator, 3);
        vm.prank(curator);
        vm.expectRevert(IGangArena.BadArenaParams.selector);
        IGangArena(address(pad)).createArena{value: 3}(sides, badSeed);
    }

    function test_open_ended_campaign_arena_no_timer_ops_close_and_ko() public {
        IGangArena.ArenaSideInput[] memory sides = new IGangArena.ArenaSideInput[](2);
        sides[0] = IGangArena.ArenaSideInput("Red Gang", "RGN", "", "", agentA, address(0));
        sides[1] = IGangArena.ArenaSideInput("Blue Gang", "BGN", "", "", agentB, address(0));

        // 1) Open-ended arena (duration == 0, no timer) stays live even 10 days later
        IGangArena.ArenaParams memory openParams = _defaultParams(0, 1, false);
        openParams.duration = 0;
        vm.prank(curator);
        (uint64 aid, address[] memory toks) = IGangArena(address(pad)).createArena(sides, openParams);
        IGangArena.ArenaView memory av0 = IGangArena(address(pad)).getArena(aid);
        assertEq(av0.endAt, 0);
        assertFalse(IGangArena(address(pad)).canSettleArena(aid));

        // Warp 10 days later -> still tradable, cannot settle yet!
        vm.warp(block.timestamp + 10 days);
        assertTrue(IGangAgentWindow(address(pad)).canTradeCurve(toks[0], humanA));
        _buyCurve(humanA, toks[0], 1.5 ether);
        _buyCurve(humanB, toks[1], 1.0 ether);
        assertFalse(IGangArena(address(pad)).canSettleArena(aid));

        // Non-curator cannot schedule end
        vm.prank(humanA);
        vm.expectRevert(IGangArena.NotArenaCurator.selector);
        IGangArena(address(pad)).scheduleArenaEnd(aid, 0);

        // Curator starts a 5-minute final sprint countdown -> Blue overtakes inside final sprint -> triggers overtime!
        uint256 tClose = block.timestamp;
        vm.prank(curator);
        IGangArena(address(pad)).scheduleArenaEnd(aid, 5 minutes);
        IGangArena.ArenaView memory av1 = IGangArena(address(pad)).getArena(aid);
        assertEq(av1.endAt, uint40(tClose + 5 minutes));

        // Cannot re-schedule once endAt is set
        vm.prank(curator);
        vm.expectRevert(IGangArena.BadArenaParams.selector);
        IGangArena(address(pad)).scheduleArenaEnd(aid, 0);

        vm.warp(tClose + 4 minutes);
        _buyCurve(humanB, toks[1], 0.8 ether); // Blue overtakes Red -> OT 1/3 (+3m)!
        IGangArena.ArenaView memory av2 = IGangArena(address(pad)).getArena(aid);
        assertEq(av2.overtimeUsed, 1);
        assertEq(av2.endAt, av1.endAt + 3 minutes);

        vm.warp(av2.endAt);
        assertTrue(IGangArena(address(pad)).canSettleArena(aid));
        IGangArena(address(pad)).settleArena(aid);
        assertEq(IGangArena(address(pad)).getArena(aid).winner, toks[1]);

        // 2) Open-ended arena also supports immediate ops close (countdownSeconds == 0) AND 7-day timed gang war
        vm.prank(curator);
        (uint64 aid2, address[] memory toks2) = IGangArena(address(pad)).createArena(sides, openParams);
        vm.warp(block.timestamp + 2 minutes);
        _buyCurve(humanA, toks2[0], 1 ether);
        vm.prank(curator);
        IGangArena(address(pad)).scheduleArenaEnd(aid2, 0);
        assertTrue(IGangArena(address(pad)).canSettleArena(aid2));
        IGangArena(address(pad)).settleArena(aid2);
        assertEq(IGangArena(address(pad)).getArena(aid2).winner, toks2[0]);

        // 3) 7-day timed campaign works and cannot be shortened by scheduleArenaEnd
        IGangArena.ArenaParams memory weekParams = _defaultParams(0, 5, false);
        weekParams.duration = 7 days;
        vm.prank(curator);
        (uint64 aid3,) = IGangArena(address(pad)).createArena(sides, weekParams);
        vm.prank(curator);
        vm.expectRevert(IGangArena.BadArenaParams.selector);
        IGangArena(address(pad)).scheduleArenaEnd(aid3, 0);
    }

    function testFuzz_arena_solvency_conservation(uint96 buyRed, uint96 buyBlue) public {
        buyRed = uint96(bound(buyRed, 0.05 ether, 5.5 ether));
        buyBlue = uint96(bound(buyBlue, 0.05 ether, 5.5 ether));

        (uint64 aid, address red, address blue,,) = _create1v1(0.2 ether, 1, true, "fuzz");
        IGangArena.ArenaView memory av0 = IGangArena(address(pad)).getArena(aid);
        vm.warp(av0.startAt + 2 minutes);

        _buyCurve(humanA, red, buyRed);
        _buyCurve(humanB, blue, buyBlue);

        vm.warp(av0.endAt);
        IGangArena(address(pad)).settleArena(aid);

        IGangArena.ArenaView memory av = IGangArena(address(pad)).getArena(aid);
        address loser = av.winner == red ? blue : red;
        address loserHolder = av.winner == red ? humanB : humanA;

        (uint256 bal, uint256 ref) = IGangArena(address(pad)).previewLoserRefund(loser, loserHolder);
        if (bal > 0 && ref > 0) {
            vm.startPrank(loserHolder);
            IERC20(loser).approve(address(pad), bal);
            IGangArena(address(pad)).claimLoserRefund(loser);
            vm.stopPrank();
        }

        // Pad must remain solvent for all remaining curve reserves + creator fees
        (,, uint128 winReal,,,,,,,,,) = pad.curves(av.winner);
        uint256 padLiabilities = uint256(winReal) + pad.creatorFeeOf(red) + pad.creatorFeeOf(blue);
        assertGe(wbnb.balanceOf(address(pad)), padLiabilities, "Pad WBNB balance must cover all liabilities");
    }
}
