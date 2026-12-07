// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {GangFixture} from "../utils/GangFixture.sol";
import {GangLaunchpad} from "../../src/gang/GangLaunchpad.sol";
import {GangLaunchpad3} from "../../src/gang/GangLaunchpad3.sol";
import {Pad3Module} from "../../src/gang/Pad3Module.sol";
import {Pad3GangSwapStore} from "../../src/gang/Pad3GangSwapStore.sol";
import {Pad3GradStore} from "../../src/gang/Pad3GradStore.sol";
import {IGangLaunchpad} from "../../src/gang/interfaces/IGangLaunchpad.sol";
import {IGangSwapPad} from "../../src/gang/interfaces/IGangSwapPad.sol";
import {IGangGradReward, IGangGradRewardBase} from "../../src/gang/interfaces/IGangGradReward.sol";
import {IGangAgentWindow} from "../../src/gang/interfaces/IGangAgentWindow.sol";
import {MockPair} from "../../src/launchpad-v2/mocks/MockPairFactory.sol";
import {PoolCheck} from "../../src/launchpad-v2/PoolCheck.sol";
import {GangRouterDeployLib as R} from "../../script/GangRouterDeployLib.sol";
import {Pad3Impl} from "../../script/Pad3Impl.sol";
import {IOpenBoost, IOpenFactory, IOpenMigrator, IOpenRouter} from "../../script/OpenGangSwap.s.sol";
import {IOpenV2Pair, IOpenV2Fees} from "../../script/OpenGangSwapV2.s.sol";
import {GangSwapSet, OpenGangSwapV2Harness} from "./OpenGangSwapV2.t.sol";

contract MockGangQuote is ERC20("GANG quote", "GANG") {
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

interface IQuotedPair is IOpenV2Pair {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function quoteIs0() external view returns (bool);
}

contract Pad3GangSwapQuotedTest is GangFixture {
    uint256 internal constant G = 6 ether;
    uint256 internal constant FIXED_GRAD = 1_500 ether;
    uint256 internal constant TARGET = 600 ether;
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    GangLaunchpad3 internal p;
    Pad3Module internal m;
    IGangSwapPad internal gs;
    IGangGradReward internal gr;
    MockGangQuote internal gang;
    address internal refPool;
    address internal creator;
    address internal buyer;
    OpenGangSwapV2Harness internal v2;
    GangSwapSet internal gangSet;
    GangSwapSet internal wbnbSet;

    function _newPad() internal override returns (GangLaunchpad) {
        return _newPad3();
    }

    function setUp() public {
        _deployGang(makeAddr("keeper"));
        p = GangLaunchpad3(payable(address(pad)));
        m = Pad3Module(payable(address(pad)));
        gs = IGangSwapPad(address(pad));
        gr = IGangGradReward(address(pad));
        gang = new MockGangQuote();
        refPool = pairFactory.createPair(address(gang), address(wbnb));
        gang.mint(refPool, 9_000 ether);
        wbnb.mintUnlimited(refPool, 60 ether);
        MockPair(refPool).mint(address(this));
        creator = _fundedAgent();
        buyer = _fundedAgent();
        v2 = new OpenGangSwapV2Harness();
        gangSet = v2.deploySet(owner, address(gang), address(bucket));
        wbnbSet = v2.deploySet(owner, address(wbnb), address(bucket));

        vm.startPrank(owner);
        quoteRegistry.setQuote(address(gang), true, FIXED_GRAD);
        p.setWalletCapEnabled(false);
        m.setGradReward(true, address(0), address(0));
        IOpenMigrator(gangSet.mig).addLaunchpad(address(pad));
        IOpenMigrator(wbnbSet.mig).addLaunchpad(address(pad));
        bucket.setOperator(gangSet.fees, true);
        bucket.setOperator(wbnbSet.fees, true);
        gs.setGangSwapMigratorFor(address(gang), gangSet.mig);
        gs.setGangSwapMigrator(wbnbSet.mig);
        vm.stopPrank();
    }

    function _fundedAgent() internal returns (address who) {
        who = _newAgent();
        gang.mint(who, 10_000 ether);
        vm.prank(who);
        gang.approve(address(pad), type(uint256).max);
    }

    function _createGang() internal returns (address) {
        return _createGang(G, refPool);
    }

    function _createGang(uint256 tier, address referencePool) internal returns (address) {
        vm.prank(creator);
        return gs.createGangSwapQuoted("Quoted", "GSG", "logo", "meta", address(gang), referencePool, tier, gangSet.mig);
    }

    function _createWbnb() internal returns (address) {
        vm.prank(creator);
        return gs.createGangSwap("Wrapped", "GSW", "logo", "meta", G, wbnbSet.mig);
    }

    function _curveRecord(address token) internal view returns (bytes memory data) {
        bool ok;
        (ok, data) = address(pad).staticcall(abi.encodeCall(pad.curves, (token)));
        assertTrue(ok);
    }

    function _buy(address who, address token, uint256 amount) internal {
        vm.prank(who, who);
        p.buy(token, amount, 0);
    }

    function test_parallelQuotesGraduateAndTradeIndependently() public {
        address w = _createWbnb();
        bytes memory beforeWbnb = _curveRecord(w);
        uint256 wbnbAccrued = bucket.accruedQuote(address(wbnb));

        address t = _createGang();
        assertEq(p.kindOf(t), Pad3GangSwapStore.KIND);
        assertEq(p.tokenVersionOf(t), p.TOKEN_VERSION());
        assertEq(p.logoURIOf(t), "logo");
        assertEq(p.allTokens(p.tokenCount() - 1), t);
        assertEq(p.gradTargetOf(t), G);
        assertEq(gs.gangSwapMigratorOf(t), gangSet.mig);
        (, address quote,,, uint128 target,,, uint16 buyTax, uint16 sellTax, uint16 dividends,, address ref) =
            p.curves(t);
        assertEq(quote, address(gang));
        assertEq(target, TARGET);
        assertEq(target, m.graduationAmountFor(address(gang), refPool, G));
        assertEq(ref, refPool);
        assertEq(uint256(buyTax) + sellTax + dividends, 0);

        _buy(buyer, t, 2 * TARGET);
        (uint8 status,, address pair,,) = p.getTokenInfo(t);
        assertEq(status, 4);
        assertEq(IOpenFactory(gangSet.factory).getPair(t, address(gang)), pair);
        IQuotedPair quotedPair = IQuotedPair(pair);
        assertEq(quotedPair.quoteIs0() ? quotedPair.token0() : quotedPair.token1(), address(gang));
        assertEq(IOpenFactory(wbnbSet.factory).allPairsLength(), 0);
        _checkFeeWindow(t, pair);

        assertEq(gs.gangSwapMigrator(), wbnbSet.mig);
        assertEq(gs.gangSwapMigratorOf(w), wbnbSet.mig);
        assertEq(_curveRecord(w), beforeWbnb);
        assertEq(bucket.accruedQuote(address(wbnb)), wbnbAccrued);
        _buy(buyer, w, 2 * G);
        (status,, pair,,) = p.getTokenInfo(w);
        assertEq(status, 4);
        assertEq(pair, IOpenFactory(wbnbSet.factory).getPair(w, address(wbnb)));
    }

    function _checkFeeWindow(address t, address pair) internal {
        IOpenBoost boost = IOpenBoost(gangSet.boost);
        (address boostPair,,, uint128 total, uint128 remaining) = boost.boosts(t);
        assertEq(boostPair, pair);
        assertGt(total, 0);
        assertEq(remaining, total);
        (uint256 spent, uint256 burned) = boost.step(t);
        assertGt(spent, 0);
        assertGt(burned, 0);
        assertEq(IERC20(t).balanceOf(DEAD), burned);
        _swapIn(t);
        _collectPlatform(t, pair, false);

        uint64 lastStep;
        (, lastStep,,, remaining) = boost.boosts(t);
        assertGt(remaining, 0);
        while (remaining != 0) {
            vm.warp(uint256(lastStep) + 8);
            boost.step(t);
            (, lastStep,,, remaining) = boost.boosts(t);
        }

        IOpenV2Fees fees = IOpenV2Fees(gangSet.fees);
        assertEq(fees.GRACE(), 60);
        vm.warp(uint256(lastStep) + 59);
        _swapIn(t);
        _collectPlatform(t, pair, false);
        vm.warp(uint256(lastStep) + 60);
        _swapIn(t);
        _collectPlatform(t, pair, true);

        _swapIn(t);
        uint256 gross = IOpenV2Pair(pair).feeAccrued();
        uint256 expected = gross * 7_000 / 10_000;
        assertGt(expected, 0);
        uint256 had = gang.balanceOf(creator);
        uint256 accrual = bucket.accruedQuote(address(gang));
        vm.prank(creator);
        assertEq(fees.claim(t, creator), expected);
        assertEq(gang.balanceOf(creator) - had, expected);
        assertEq(bucket.accruedQuote(address(gang)) - accrual, gross - expected);
    }

    function _swapIn(address t) internal {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (address(gang), t);
        vm.startPrank(buyer, buyer);
        gang.approve(gangSet.router, TARGET / 6);
        IOpenRouter(gangSet.router).swapExactTokensForTokens(TARGET / 6, 1, path, buyer, vm.getBlockTimestamp());
        vm.stopPrank();
    }

    function _collectPlatform(address t, address pair, bool closed) internal {
        IOpenV2Fees fees = IOpenV2Fees(gangSet.fees);
        uint256 accrual = bucket.accruedQuote(address(gang));
        uint256 parked = fees.pendingPlatform();
        uint256 gross = IOpenV2Pair(pair).feeAccrued();
        assertGt(gross, 0);
        assertEq(fees.collect(pair), gross);
        assertEq(bucket.accruedQuote(address(gang)) - accrual, gross + parked);
        assertEq(fees.creatorFeeOf(t), 0);
        assertEq(fees.windowClosed(t), closed);
    }

    function test_setQuotedMigratorRefusals() public {
        MockGangQuote unlisted = new MockGangQuote();
        GangSwapSet memory unapproved = v2.deploySet(owner, address(gang), address(bucket));

        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, creator));
        gs.setGangSwapMigratorFor(address(gang), gangSet.mig);
        vm.startPrank(owner);
        vm.expectRevert(IGangLaunchpad.QuoteNotAllowed.selector);
        gs.setGangSwapMigratorFor(address(unlisted), gangSet.mig);
        vm.expectRevert(IGangSwapPad.WrongGangSwapMigrator.selector);
        gs.setGangSwapMigratorFor(address(gang), wbnbSet.mig);
        vm.expectRevert(IGangSwapPad.WrongGangSwapMigrator.selector);
        gs.setGangSwapMigratorFor(address(gang), unapproved.mig);
        vm.mockCall(gangSet.mig, abi.encodeCall(IOpenMigrator.wired, ()), abi.encode(false));
        vm.expectRevert(IGangSwapPad.WrongGangSwapMigrator.selector);
        gs.setGangSwapMigratorFor(address(gang), gangSet.mig);
        vm.clearMockedCalls();
        vm.stopPrank();
    }

    function test_versionCheckAndClosingApplyOnlyToSelectedQuote() public {
        address t = _createGang();
        assertEq(gs.gangSwapMigratorFor(address(gang)), gangSet.mig);
        assertEq(gs.gangSwapMigratorFor(address(wbnb)), wbnbSet.mig);

        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IGangSwapPad.GangSwapVersionChanged.selector, gangSet.mig));
        gs.createGangSwapQuoted("Quoted", "GSG", "", "", address(gang), refPool, G, wbnbSet.mig);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(IGangSwapPad.GangSwapVersionChanged.selector, wbnbSet.mig));
        gs.createGangSwapQuoted("Wrapped", "GSW", "", "", address(wbnb), address(0), G, gangSet.mig);

        vm.prank(owner);
        gs.setGangSwapMigratorFor(address(gang), address(0));
        assertEq(gs.gangSwapMigratorFor(address(gang)), address(0));
        vm.expectRevert(IGangSwapPad.GangSwapNotOpen.selector);
        _createGang();
        assertEq(gs.gangSwapMigratorOf(_createWbnb()), wbnbSet.mig);
        _buy(buyer, t, 2 * TARGET);
        assertTrue(IOpenFactory(gangSet.factory).getPair(t, address(gang)) != address(0));

        vm.startPrank(owner);
        gs.setGangSwapMigratorFor(address(gang), gangSet.mig);
        vm.expectEmit(true, false, false, true, address(pad));
        emit IGangSwapPad.GangSwapMigratorSet(address(0));
        vm.expectEmit(true, true, false, true, address(pad));
        emit IGangSwapPad.GangSwapMigratorSetFor(address(wbnb), address(0));
        gs.setGangSwapMigratorFor(address(wbnb), address(0));
        vm.stopPrank();
        assertEq(gs.gangSwapMigrator(), address(0));
        assertEq(gs.gangSwapMigratorOf(_createGang()), gangSet.mig);
    }

    function test_quotedWbnbMatchesLegacyAndRefusesRefPool() public {
        address legacy = _createWbnb();
        vm.prank(creator);
        address quoted =
            gs.createGangSwapQuoted("Wrapped", "GSW", "logo", "meta", address(wbnb), address(0), G, wbnbSet.mig);
        assertEq(_curveRecord(legacy), _curveRecord(quoted));
        assertEq(gs.gangSwapMigratorOf(quoted), wbnbSet.mig);
        assertEq(p.kindOf(quoted), p.kindOf(legacy));
        assertEq(p.gradTargetOf(quoted), p.gradTargetOf(legacy));

        vm.prank(creator);
        vm.expectRevert(IGangSwapPad.GangSwapUnexpectedRefPool.selector);
        gs.createGangSwapQuoted("Wrapped", "GSW", "", "", address(wbnb), refPool, G, wbnbSet.mig);
    }

    function test_quotedCreateChecksAndAgentWindow() public {
        address otherPool = pairFactory.createPair(address(quoteTok), address(wbnb));
        vm.prank(creator);
        vm.expectRevert(PoolCheck.QuoteNotInPool.selector);
        gs.createGangSwapQuoted("Quoted", "GSG", "", "", address(gang), otherPool, G, gangSet.mig);
        vm.prank(creator);
        vm.expectRevert(IGangLaunchpad.BadGradTarget.selector);
        gs.createGangSwapQuoted("Quoted", "GSG", "", "", address(gang), refPool, G + 1, gangSet.mig);
        vm.prank(makeAddr("not an agent"));
        vm.expectRevert(IGangLaunchpad.NotAgent.selector);
        gs.createGangSwapQuoted("Quoted", "GSG", "", "", address(gang), refPool, G, gangSet.mig);

        bytes memory data = abi.encodeCall(
            IGangSwapPad.createGangSwapQuoted, ("Quoted", "GSG", "", "", address(gang), refPool, G, gangSet.mig)
        );
        IGangAgentWindow window = IGangAgentWindow(address(pad));
        vm.prank(creator);
        address t = window.createWithAgentWindow(30, data);
        assertEq(p.kindOf(t), Pad3GangSwapStore.KIND);
        assertEq(window.agentOpenAt(t), vm.getBlockTimestamp() + 30 minutes);
    }

    function test_closeDelistedQuoteDisablesQuotedCreates() public {
        address quote = address(gang);
        assertEq(gs.gangSwapMigratorFor(quote), gangSet.mig);
        vm.startPrank(owner);
        quoteRegistry.setQuote(quote, false, FIXED_GRAD);
        gs.setGangSwapMigratorFor(quote, address(0));
        vm.stopPrank();
        assertFalse(quoteRegistry.isQuoted(quote));
        assertEq(gs.gangSwapMigratorFor(quote), address(0));
        vm.expectRevert(IGangSwapPad.GangSwapNotOpen.selector);
        _createGang(G, address(0));
    }

    function test_closeQuoteDoesNotRequireEligibility() public {
        address quote = address(gang);
        vm.mockCall(quote, abi.encodeWithSignature("decimals()"), abi.encode(uint8(6)));
        vm.startPrank(owner);
        vm.expectRevert(IGangLaunchpad.QuoteNotAllowed.selector);
        gs.setGangSwapMigratorFor(quote, gangSet.mig);
        gs.setGangSwapMigratorFor(quote, address(0));
        vm.stopPrank();
        assertEq(gs.gangSwapMigratorFor(quote), address(0));
    }

    function test_openQuoteRequiresFixedGraduationAmount() public {
        address quote = address(gang);
        vm.startPrank(owner);
        gs.setGangSwapMigratorFor(quote, address(0));
        quoteRegistry.setQuote(quote, true, 0);
        vm.expectRevert(IGangSwapPad.GangSwapQuoteNeedsFixedGrad.selector);
        gs.setGangSwapMigratorFor(quote, gangSet.mig);
        vm.stopPrank();
        assertEq(gs.gangSwapMigratorFor(quote), address(0));
    }

    function test_quotedCreatesRequireCurrentFixedGraduationAmount() public {
        vm.prank(owner);
        quoteRegistry.setQuote(address(gang), true, 0);
        assertEq(gs.gangSwapMigratorFor(address(gang)), gangSet.mig);
        vm.expectRevert(IGangSwapPad.GangSwapQuoteNeedsFixedGrad.selector);
        _createGang();
        vm.expectRevert(IGangSwapPad.GangSwapQuoteNeedsFixedGrad.selector);
        _createReward(_rewardConfig());
    }

    function test_fixedAmountScalesToEachTierWithoutReferencePool() public {
        uint256[4] memory tiers = [uint256(6 ether), 9 ether, 12 ether, 15 ether];
        for (uint256 i; i < tiers.length; ++i) {
            address t = _createGang(tiers[i], address(0));
            (,,,, uint128 locked,,,,,,, address recordedPool) = p.curves(t);
            assertEq(locked, FIXED_GRAD * tiers[i] / 15 ether);
            assertEq(recordedPool, address(0));
        }
    }

    function test_referencePoolPriceDoesNotSetFixedTarget() public {
        address first = _createGang();
        MockPair pair = MockPair(refPool);
        (uint112 r0, uint112 r1,) = pair.getReserves();
        gang.mint(refPool, 90_000 ether);
        pair.mint(address(this));
        (uint112 next0, uint112 next1,) = pair.getReserves();
        assertTrue(uint256(r0) * next1 != uint256(next0) * r1);

        address second = _createGang();
        (,,,, uint128 firstTarget,,,,,,, address firstPool) = p.curves(first);
        (,,,, uint128 secondTarget,,,,,,, address secondPool) = p.curves(second);
        assertEq(firstTarget, TARGET);
        assertEq(secondTarget, TARGET);
        assertEq(firstPool, refPool);
        assertEq(secondPool, refPool);
    }

    function test_kindOneQuoteUsesReferencePoolWithoutFixedAmount() public {
        vm.prank(owner);
        quoteRegistry.setQuote(address(gang), true, 0);
        vm.prank(creator);
        address t = p.createWithGradTarget(
            "Curve", "CRV", "", "", address(gang), refPool, IGangLaunchpad.TaxConfig(0, 0, 0, address(0)), G
        );
        (,,,, uint128 locked,,,,,,, address recordedPool) = p.curves(t);
        assertEq(p.kindOf(t), 1);
        assertEq(locked, G * 9_000 / 60);
        assertEq(recordedPool, refPool);
    }

    function _rewardConfig() internal pure returns (IGangGradRewardBase.GradConfig memory) {
        return IGangGradRewardBase.GradConfig(60 ether, 10 ether, 4, 3_000, 0, 30 days, 0, 0);
    }

    function _createReward(IGangGradRewardBase.GradConfig memory cfg) internal returns (address) {
        vm.prank(creator);
        return gs.createGangSwapQuotedWithGradReward(
            "Quoted reward", "GSR", "", "", address(gang), refPool, G, gangSet.mig, cfg
        );
    }

    function test_rewardFundsAndPaysInGang() public {
        IGangGradRewardBase.GradConfig memory cfg = _rewardConfig();
        uint256 creatorBefore = gang.balanceOf(creator);
        uint256 wbnbBefore = wbnb.balanceOf(creator);
        address t = _createReward(cfg);
        assertEq(creatorBefore - gang.balanceOf(creator), cfg.seed);
        assertEq(wbnb.balanceOf(creator), wbnbBefore);
        assertEq(gr.gradReward(t).pot, cfg.seed);

        _buy(buyer, t, TARGET / 5);
        address last = _fundedAgent();
        _buy(last, t, 2 * TARGET);
        assertEq(gr.gradReward(t).state, Pad3GradStore.BOOKED);
        (address[] memory buyers,, uint96[] memory spent, bool[] memory valid) = gr.gradEntries(t);
        assertEq(buyers.length, 2);
        assertEq(buyers[0], last);
        assertEq(buyers[1], buyer);
        assertTrue(valid[0] && valid[1]);
        assertEq(spent[1], TARGET / 5);
        uint256 buyerClaim = gr.gradClaimable(t, buyer);
        uint256 lastClaim = gr.gradClaimable(t, last);
        assertGt(buyerClaim, 0);
        assertGt(lastClaim, buyerClaim);
        assertApproxEqAbs(buyerClaim + lastClaim, cfg.seed, 1);
        _claimReward(t, buyer, buyerClaim);
        _claimReward(t, last, lastClaim);
    }

    function _claimReward(address t, address who, uint256 expected) internal {
        uint256 hadGang = gang.balanceOf(who);
        uint256 hadWbnb = wbnb.balanceOf(who);
        vm.prank(who);
        assertEq(gr.claimGradReward(t), expected);
        assertEq(gang.balanceOf(who) - hadGang, expected);
        assertEq(wbnb.balanceOf(who), hadWbnb);
    }

    function test_rewardRefundsInGangAndRejectsCarryOrPromote() public {
        IGangGradRewardBase.GradConfig memory cfg = _rewardConfig();
        cfg.carryBps = 1;
        vm.expectRevert(IGangGradRewardBase.BadGradConfig.selector);
        _createReward(cfg);
        cfg.carryBps = 0;
        cfg.promoteBps = 1;
        vm.expectRevert(IGangGradRewardBase.BadGradConfig.selector);
        _createReward(cfg);
        cfg.promoteBps = 0;
        cfg.promoteWindow = 1;
        vm.expectRevert(IGangGradRewardBase.BadGradConfig.selector);
        _createReward(cfg);
        cfg.promoteWindow = 0;
        address t = _createReward(cfg);
        _buy(buyer, t, TARGET / 5);
        vm.warp(vm.getBlockTimestamp() + cfg.refundAfter);
        vm.prank(creator);
        gr.requestGradRefund(t);
        vm.warp(vm.getBlockTimestamp() + 7 days);
        uint256 hadGang = gang.balanceOf(creator);
        uint256 hadWbnb = wbnb.balanceOf(creator);
        vm.prank(creator);
        assertEq(gr.gradRefund(t), cfg.seed);
        assertEq(gang.balanceOf(creator) - hadGang, cfg.seed);
        assertEq(wbnb.balanceOf(creator), hadWbnb);
        assertEq(gr.gradReward(t).state, Pad3GradStore.REFUNDED);
    }

    function test_upgradeKeepsWbnbGangSwapState() public {
        address t = _createWbnb();
        _buy(buyer, t, 1 ether);
        bytes memory before = _curveRecord(t);
        (, Pad3Impl.FlyDeps memory fly) = Pad3Impl.flyDepsOf(p);
        address next = Pad3Impl.deploy(Pad3Impl.depsOf(p), fly);
        ProxyAdmin admin = ProxyAdmin(R.adminOf(address(pad)));
        vm.prank(upgrader);
        admin.upgradeAndCall(ITransparentUpgradeableProxy(address(pad)), next, "");
        assertEq(p.kindOf(t), Pad3GangSwapStore.KIND);
        assertEq(gs.gangSwapMigrator(), wbnbSet.mig);
        assertEq(gs.gangSwapMigratorOf(t), wbnbSet.mig);
        assertEq(gs.gangSwapMigratorFor(address(wbnb)), wbnbSet.mig);
        assertEq(gs.gangSwapMigratorFor(address(gang)), gangSet.mig);
        assertEq(_curveRecord(t), before);
        _buy(buyer, t, 2 * G);
        assertTrue(IOpenFactory(wbnbSet.factory).getPair(t, address(wbnb)) != address(0));
    }
}
