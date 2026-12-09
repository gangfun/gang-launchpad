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
import {Pad3VanityDeployer} from "../../src/gang/Pad3VanityDeployer.sol";
import {IGangLaunchpad} from "../../src/gang/interfaces/IGangLaunchpad.sol";
import {IGangSwapPad} from "../../src/gang/interfaces/IGangSwapPad.sol";
import {IGangGradReward, IGangGradRewardBase} from "../../src/gang/interfaces/IGangGradReward.sol";
import {IGangAgentWindow} from "../../src/gang/interfaces/IGangAgentWindow.sol";
import {MockPair} from "../../src/launchpad-v2/mocks/MockPairFactory.sol";
import {PoolCheck} from "../../src/launchpad-v2/PoolCheck.sol";
import {GangRouterDeployLib as R} from "../../script/GangRouterDeployLib.sol";
import {Pad3Impl} from "../../script/Pad3Impl.sol";
import {Pad3VanitySalt} from "../../script/Pad3VanitySalt.sol";
import {IOpenBoost, IOpenFactory, IOpenMigrator, IOpenRouter} from "../../script/OpenGangSwap.s.sol";
import {GangSwapSet, OpenGangSwapV2Harness} from "./OpenGangSwapV2.t.sol";

contract MockMultiQuote is ERC20 {
    constructor(string memory n, string memory s) ERC20(n, s) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

interface IV3Migrator is IOpenMigrator {
    function pairOf(address token) external view returns (address);
}

interface IV3Boost {
    function STEP_GAP() external view returns (uint256);
    function nextStep(address token) external view returns (uint256 quoteIn, bool ready);
    function step(address token) external returns (uint256 quoteIn, uint256 tokensOut);
    function boosts(address token)
        external
        view
        returns (address pair, uint64 lastStepAt, bool quoteIs0, address quote, uint128 v, uint128 left);
}

interface IV3Fees {
    function GRACE() external view returns (uint256);
    function collect(address pair) external returns (uint256);
    function claim(address token, address to) external returns (uint256);
    function flushPlatform(address quote) external;
    function pendingPlatformOf(address quote) external view returns (uint256);
    function creatorFeeOf(address token) external view returns (uint256);
    function windowClosed(address token) external view returns (bool);
}

/// @notice End-to-end tests for Multi-Quote GangSwap v3 on GangLaunchpad 3.0:
///         Phase 1 (QuoteRegistry whitelist + refPool dynamic pricing), quote blocking,
///         Phase 2 (permissionless allowAnyQuote + elevated refPool depth floor),
///         parallel multi-quote isolation, coexistence with WBNB/GANG v2, and upgrade persistence.
contract Pad3GangSwapMultiQuoteTest is GangFixture {
    uint256 internal constant G = 6 ether;
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    GangLaunchpad3 internal p;
    Pad3Module internal m;
    IGangSwapPad internal gs;
    IGangGradReward internal gr;

    MockMultiQuote internal quoteX;
    MockMultiQuote internal quoteY;
    MockMultiQuote internal usdt;
    MockMultiQuote internal memeQuote;

    address internal refX;
    address internal refY;
    address internal usdtWbnbBridge;
    address internal refMeme;

    address internal creator;
    address internal buyer;
    address internal trader;

    OpenGangSwapV2Harness internal v2;
    GangSwapSet internal wbnbSet;
    GangSwapSet internal v3Set;

    function _newPad() internal override returns (GangLaunchpad) {
        return _newPad3();
    }

    function _deployV3Set(address owner_, address wbnb_, address bucket_) internal returns (GangSwapSet memory s) {
        uint256 n = vm.getNonce(address(this));
        address mAddr = vm.computeCreateAddress(address(this), n);
        address bAddr = vm.computeCreateAddress(address(this), n + 1);
        address fAddr = vm.computeCreateAddress(address(this), n + 2);
        address facAddr = vm.computeCreateAddress(address(this), n + 3);

        s.mig = deployCode(
            "gangswap/out/GangSwapV3Migrator.sol/GangSwapV3Migrator.json", abi.encode(owner_, facAddr, bAddr)
        );
        s.boost = deployCode("gangswap/out/GangSwapV3Boost.sol/GangSwapV3Boost.json", abi.encode(mAddr, facAddr));
        s.fees = deployCode(
            "gangswap/out/GangSwapV3Fees.sol/GangSwapV3Fees.json", abi.encode(facAddr, mAddr, bucket_, bAddr)
        );
        s.factory = deployCode("gangswap/out/GangSwapV2Pair.sol/GangSwapV2Factory.json", abi.encode(mAddr, fAddr));
        s.router = deployCode("gangswap/out/GangSwapV2Router.sol/GangSwapV2Router.json", abi.encode(s.factory, wbnb_));
        assertEq(s.mig, mAddr);
        assertEq(s.boost, bAddr);
        assertEq(s.fees, fAddr);
        assertEq(s.factory, facAddr);
    }

    function _seedPair(address a, address b, uint256 amtA, uint256 amtB) internal returns (address pair) {
        pair = pairFactory.createPair(a, b);
        if (a == address(wbnb)) wbnb.mintUnlimited(pair, amtA);
        else MockMultiQuote(a).mint(pair, amtA);
        if (b == address(wbnb)) wbnb.mintUnlimited(pair, amtB);
        else MockMultiQuote(b).mint(pair, amtB);
        MockPair(pair).mint(address(this));
    }

    function setUp() public {
        _deployGang(makeAddr("keeper"));
        p = GangLaunchpad3(payable(address(pad)));
        m = Pad3Module(payable(address(pad)));
        gs = IGangSwapPad(address(pad));
        gr = IGangGradReward(address(pad));

        quoteX = new MockMultiQuote("Quote X", "QX");
        quoteY = new MockMultiQuote("Quote Y", "QY");
        usdt = new MockMultiQuote("Tether", "USDT");
        memeQuote = new MockMultiQuote("Meme Quote", "MEMEQ");

        // quoteX / WBNB: 10 BNB depth, 1000 QX per BNB => 6 BNB tier = 6,000 QX
        refX = _seedPair(address(quoteX), address(wbnb), 10_000 ether, 10 ether);
        // USDT / WBNB bridge: 500 USDT per BNB (100 BNB depth)
        usdtWbnbBridge = _seedPair(address(usdt), address(wbnb), 50_000 ether, 100 ether);
        // quoteY / USDT: 2000 USDT depth (= 4 BNB), 2 QY per USDT => 1000 QY per BNB => 6 BNB = 6,000 QY
        refY = _seedPair(address(quoteY), address(usdt), 4_000 ether, 2_000 ether);
        // memeQuote / WBNB: 5 BNB depth initially (passes 1 BNB floor, fails 20 BNB permissionless floor)
        refMeme = _seedPair(address(memeQuote), address(wbnb), 50_000 ether, 5 ether);

        creator = _newAgent();
        buyer = _newAgent();
        trader = makeAddr("trader");

        for (uint256 i; i < 2; i++) {
            address who = i == 0 ? creator : buyer;
            quoteX.mint(who, 1_000_000 ether);
            quoteY.mint(who, 1_000_000 ether);
            memeQuote.mint(who, 1_000_000 ether);
            vm.startPrank(who);
            quoteX.approve(address(pad), type(uint256).max);
            quoteY.approve(address(pad), type(uint256).max);
            memeQuote.approve(address(pad), type(uint256).max);
            vm.stopPrank();
        }

        v2 = new OpenGangSwapV2Harness();
        wbnbSet = v2.deploySet(owner, address(wbnb), address(bucket));
        v3Set = _deployV3Set(owner, address(wbnb), address(bucket));

        vm.startPrank(owner);
        p.setWalletCapEnabled(false);
        p.setBridgePool(address(usdt), usdtWbnbBridge);
        m.setGradReward(true, address(0), address(0));
        IOpenMigrator(wbnbSet.mig).addLaunchpad(address(pad));
        IOpenMigrator(v3Set.mig).addLaunchpad(address(pad));
        bucket.setOperator(wbnbSet.fees, true);
        bucket.setOperator(v3Set.fees, true);
        gs.setGangSwapMigrator(wbnbSet.mig);
        gs.setGangSwapDefaultMigrator(v3Set.mig);
        vm.stopPrank();
    }

    function _finishBoost(address tok) internal {
        IV3Boost b = IV3Boost(v3Set.boost);
        while (true) {
            (, bool ready) = b.nextStep(tok);
            (,,,,, uint128 left) = b.boosts(tok);
            if (left == 0) break;
            if (!ready) vm.warp(vm.getBlockTimestamp() + b.STEP_GAP());
            b.step(tok);
        }
    }

    function test_defaultMigratorValidation() public {
        // Single-quote v2 migrator rejected as default migrator
        vm.prank(owner);
        vm.expectRevert(IGangSwapPad.WrongGangSwapMigrator.selector);
        gs.setGangSwapDefaultMigrator(wbnbSet.mig);

        // Multi-quote v3 migrator rejected as WBNB single-quote migrator
        vm.prank(owner);
        vm.expectRevert(IGangSwapPad.WrongGangSwapMigrator.selector);
        gs.setGangSwapMigrator(v3Set.mig);

        // Unregistered v3 migrator rejected
        GangSwapSet memory fresh = _deployV3Set(owner, address(wbnb), address(bucket));
        vm.prank(owner);
        vm.expectRevert(IGangSwapPad.WrongGangSwapMigrator.selector);
        gs.setGangSwapDefaultMigrator(fresh.mig);

        assertEq(gs.gangSwapDefaultMigrator(), v3Set.mig);
    }

    function test_phase1_whitelistWithRefPoolPricingAndParallelQuotes() public {
        // Before listing in QuoteRegistry: closed
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), address(0));
        vm.prank(creator);
        vm.expectRevert(IGangSwapPad.GangSwapNotOpen.selector);
        gs.createGangSwapQuoted("X1", "X1", "", "", address(quoteX), refX, G, v3Set.mig);

        // Safe signs a single QuoteRegistry.setQuote(quote, true, 0) — zero fixed grad, uses refPool!
        vm.startPrank(owner);
        quoteRegistry.setQuote(address(quoteX), true, 0);
        quoteRegistry.setQuote(address(quoteY), true, 0);
        vm.stopPrank();

        assertEq(gs.gangSwapMigratorFor(address(quoteX)), v3Set.mig);
        assertEq(gs.gangSwapMigratorFor(address(quoteY)), v3Set.mig);

        // Missing refPool reverts RefPoolRequired
        vm.prank(creator);
        vm.expectRevert(IGangLaunchpad.RefPoolRequired.selector);
        gs.createGangSwapQuoted("X1", "X1", "", "", address(quoteX), address(0), G, v3Set.mig);

        // Create two tokens with different quotes (direct WBNB refPool & USDT-bridged refPool) on ONE v3 set
        vm.startPrank(creator);
        address tokX = gs.createGangSwapQuoted("Token X", "TX", "logo", "meta", address(quoteX), refX, G, v3Set.mig);
        address tokY = gs.createGangSwapQuoted("Token Y", "TY", "logo", "meta", address(quoteY), refY, G, v3Set.mig);
        vm.stopPrank();

        assertEq(gs.gangSwapMigratorOf(tokX), v3Set.mig);
        assertEq(gs.gangSwapMigratorOf(tokY), v3Set.mig);
        (,,,, uint128 gradX,,,,,,, address recRefX) = p.curves(tokX);
        (,,,, uint128 gradY,,,,,,, address recRefY) = p.curves(tokY);
        assertEq(gradX, 6_000 ether);
        assertEq(gradY, 6_000 ether);
        assertEq(recRefX, refX);
        assertEq(recRefY, refY);

        // Graduate both tokens into the shared v3 factory
        vm.startPrank(buyer, buyer);
        p.buy(tokX, 7_000 ether, 0);
        p.buy(tokY, 7_000 ether, 0);
        vm.stopPrank();

        address pairX = IOpenFactory(v3Set.factory).getPair(tokX, address(quoteX));
        address pairY = IOpenFactory(v3Set.factory).getPair(tokY, address(quoteY));
        assertTrue(pairX != address(0) && pairY != address(0));
        assertEq(IV3Migrator(v3Set.mig).pairOf(tokX), pairX);
        assertEq(IV3Migrator(v3Set.mig).pairOf(tokY), pairY);

        // Run boost to completion and settle closing collection
        _finishBoost(tokX);
        _finishBoost(tokY);
        vm.warp(vm.getBlockTimestamp() + IV3Fees(v3Set.fees).GRACE() + 1);
        IV3Fees(v3Set.fees).collect(pairX);
        IV3Fees(v3Set.fees).collect(pairY);
        assertTrue(IV3Fees(v3Set.fees).windowClosed(tokX));
        assertTrue(IV3Fees(v3Set.fees).windowClosed(tokY));

        // Trade on shared v3 router in both quotes and verify 70/30 creator/platform fee split per quote
        quoteX.mint(trader, 100 ether);
        quoteY.mint(trader, 200 ether);
        address[] memory pathX = new address[](2);
        pathX[0] = address(quoteX);
        pathX[1] = tokX;
        address[] memory pathY = new address[](2);
        pathY[0] = address(quoteY);
        pathY[1] = tokY;

        vm.startPrank(trader);
        quoteX.approve(v3Set.router, 100 ether);
        IOpenRouter(v3Set.router).swapExactTokensForTokens(100 ether, 1, pathX, trader, vm.getBlockTimestamp());
        quoteY.approve(v3Set.router, 200 ether);
        IOpenRouter(v3Set.router).swapExactTokensForTokens(200 ether, 1, pathY, trader, vm.getBlockTimestamp());
        vm.stopPrank();

        uint256 bxBefore = bucket.accruedQuote(address(quoteX));
        uint256 byBefore = bucket.accruedQuote(address(quoteY));
        uint256 cxBefore = quoteX.balanceOf(creator);
        uint256 cyBefore = quoteY.balanceOf(creator);

        vm.startPrank(creator);
        assertEq(IV3Fees(v3Set.fees).claim(tokX, creator), 0.7 ether);
        assertEq(IV3Fees(v3Set.fees).claim(tokY, creator), 1.4 ether);
        vm.stopPrank();

        assertEq(quoteX.balanceOf(creator) - cxBefore, 0.7 ether);
        assertEq(bucket.accruedQuote(address(quoteX)) - bxBefore, 0.3 ether);
        assertEq(quoteY.balanceOf(creator) - cyBefore, 1.4 ether);
        assertEq(bucket.accruedQuote(address(quoteY)) - byBefore, 0.6 ether);
    }

    function test_quoteBlockingOverridesDefaultMigratorWithoutDelistingRegistry() public {
        vm.prank(owner);
        quoteRegistry.setQuote(address(quoteX), true, 0);
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), v3Set.mig);

        // Block quoteX on GangSwap only
        vm.prank(owner);
        gs.setGangSwapQuoteBlocked(address(quoteX), true);
        assertTrue(gs.gangSwapQuoteBlocked(address(quoteX)));
        assertTrue(quoteRegistry.isQuoted(address(quoteX)));
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), address(0));

        vm.prank(creator);
        vm.expectRevert(IGangSwapPad.GangSwapNotOpen.selector);
        gs.createGangSwapQuoted("Blocked", "BLK", "", "", address(quoteX), refX, G, v3Set.mig);

        // Normal curve create still works!
        vm.prank(creator);
        address normal = p.createWithGradTarget(
            "Normal", "NRM", "", "", address(quoteX), refX, IGangLaunchpad.TaxConfig(0, 0, 0, address(0)), G
        );
        assertEq(p.kindOf(normal), 1);

        // Unblock re-opens GangSwap
        vm.prank(owner);
        gs.setGangSwapQuoteBlocked(address(quoteX), false);
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), v3Set.mig);
    }

    function test_phase2_permissionlessAllowAnyQuoteEnforcesElevatedDepthFloor() public {
        // Invalid minDepth (< 1 BNB) rejected
        vm.prank(owner);
        vm.expectRevert(IGangSwapPad.BadGangSwapConfig.selector);
        gs.setGangSwapAnyQuote(true, 0.5 ether);

        // Enable permissionless mode with default 20 BNB depth floor (emits normalized effective floor)
        vm.prank(owner);
        vm.expectEmit(false, false, false, true, address(pad));
        emit IGangSwapPad.GangSwapAnyQuoteSet(true, uint128(Pad3GangSwapStore.DEFAULT_ANY_QUOTE_MIN_DEPTH_BNB));
        gs.setGangSwapAnyQuote(true, 0);
        (bool allowAny, uint128 minDepth) = gs.gangSwapAnyQuoteConfig();
        assertTrue(allowAny);
        assertEq(minDepth, Pad3GangSwapStore.DEFAULT_ANY_QUOTE_MIN_DEPTH_BNB);

        // address(0) stays closed even in permissionless mode
        assertEq(gs.gangSwapMigratorFor(address(0)), address(0));
        // Unlisted memeQuote now sees defaultMigrator
        assertEq(gs.gangSwapMigratorFor(address(memeQuote)), v3Set.mig);

        // memeQuote has only 5 BNB refPool depth => rejected by 20 BNB floor!
        vm.prank(creator);
        vm.expectRevert(PoolCheck.ThinReferencePool.selector);
        gs.createGangSwapQuoted("ThinMeme", "THIN", "", "", address(memeQuote), refMeme, G, v3Set.mig);

        // Deepen memeQuote refPool to 25 BNB => now accepted!
        memeQuote.mint(refMeme, 200_000 ether);
        wbnb.mintUnlimited(refMeme, 20 ether);
        MockPair(refMeme).mint(address(this));

        vm.prank(creator);
        address tok = gs.createGangSwapQuoted("DeepMeme", "DEEP", "", "", address(memeQuote), refMeme, G, v3Set.mig);
        assertEq(gs.gangSwapMigratorOf(tok), v3Set.mig);
        (,,,, uint128 gradAmt,,,,,,,) = p.curves(tok);
        assertEq(gradAmt, 60_000 ether);

        // Meanwhile, a QuoteRegistry-listed quote still only needs 1 BNB depth
        MockMultiQuote vetted = new MockMultiQuote("Vetted", "VET");
        address refVetted = _seedPair(address(vetted), address(wbnb), 2_000 ether, 2 ether);
        vm.prank(owner);
        quoteRegistry.setQuote(address(vetted), true, 0);
        vm.prank(creator);
        address tokV = gs.createGangSwapQuoted("VettedTok", "VT", "", "", address(vetted), refVetted, G, v3Set.mig);
        assertEq(gs.gangSwapMigratorOf(tokV), v3Set.mig);
    }

    function test_quotedGradRewardWithDefaultMigrator() public {
        vm.prank(owner);
        quoteRegistry.setQuote(address(quoteX), true, 0);
        IGangGradRewardBase.GradConfig memory cfg =
            IGangGradRewardBase.GradConfig(100 ether, 10 ether, 4, 3_000, 0, 30 days, 0, 0);
        vm.prank(creator);
        address tok =
            gs.createGangSwapQuotedWithGradReward("RewardX", "RWX", "", "", address(quoteX), refX, G, v3Set.mig, cfg);
        assertEq(gr.gradReward(tok).pot, 100 ether);
        vm.prank(buyer, buyer);
        p.buy(tok, 7_000 ether, 0);
        assertEq(gr.gradReward(tok).state, Pad3GradStore.BOOKED);
    }

    function test_upgradePreservesMultiQuoteGangSwapConfig() public {
        vm.startPrank(owner);
        quoteRegistry.setQuote(address(quoteX), true, 0);
        gs.setGangSwapAnyQuote(true, 30 ether);
        gs.setGangSwapQuoteBlocked(address(quoteY), true);
        vm.stopPrank();

        (, Pad3Impl.FlyDeps memory fly) = Pad3Impl.flyDepsOf(p);
        address next = Pad3Impl.deploy(Pad3Impl.depsOf(p), fly);
        ProxyAdmin admin = ProxyAdmin(R.adminOf(address(pad)));
        vm.prank(upgrader);
        admin.upgradeAndCall(ITransparentUpgradeableProxy(address(pad)), next, "");

        assertEq(gs.gangSwapMigrator(), wbnbSet.mig);
        assertEq(gs.gangSwapDefaultMigrator(), v3Set.mig);
        (bool allowAny, uint128 minDepth) = gs.gangSwapAnyQuoteConfig();
        assertTrue(allowAny);
        assertEq(minDepth, 30 ether);
        assertTrue(gs.gangSwapQuoteBlocked(address(quoteY)));
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), v3Set.mig);
    }

    function test_closeDedicatedQuoteWithZeroDoesNotFallBackToDefaultMigrator() public {
        // Zero quote address is rejected even when passing migrator == 0
        vm.prank(owner);
        vm.expectRevert(IGangLaunchpad.QuoteNotAllowed.selector);
        gs.setGangSwapMigratorFor(address(0), address(0));

        // Deploy a dedicated v2 set for quoteX (like mainnet GANG v2)
        GangSwapSet memory dedSet = v2.deploySet(owner, address(quoteX), address(bucket));
        vm.startPrank(owner);
        quoteRegistry.setQuote(address(quoteX), true, 15_000 ether);
        IOpenMigrator(dedSet.mig).addLaunchpad(address(pad));
        bucket.setOperator(dedSet.fees, true);
        gs.setGangSwapMigratorFor(address(quoteX), dedSet.mig);
        vm.stopPrank();
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), dedSet.mig);

        // Emergency close via setGangSwapMigratorFor(quoteX, 0) MUST fully close quoteX, NOT fall back to v3Set.mig!
        vm.prank(owner);
        gs.setGangSwapMigratorFor(address(quoteX), address(0));
        assertTrue(gs.gangSwapQuoteBlocked(address(quoteX)));
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), address(0));
        vm.prank(creator);
        vm.expectRevert(IGangSwapPad.GangSwapNotOpen.selector);
        gs.createGangSwapQuoted("Closed", "CLS", "", "", address(quoteX), refX, G, v3Set.mig);

        // Explicitly unblocking opts quoteX into defaultMigrator
        vm.prank(owner);
        gs.setGangSwapQuoteBlocked(address(quoteX), false);
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), v3Set.mig);

        // Re-opening a dedicated migrator automatically clears a block
        vm.startPrank(owner);
        gs.setGangSwapQuoteBlocked(address(quoteX), true);
        gs.setGangSwapMigratorFor(address(quoteX), dedSet.mig);
        vm.stopPrank();
        assertFalse(gs.gangSwapQuoteBlocked(address(quoteX)));
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), dedSet.mig);
    }

    function test_defaultMigratorUsesFixedGradWhenRegistrySetsAmount() public {
        vm.prank(owner);
        quoteRegistry.setQuote(address(quoteX), true, 15_000 ether);
        assertEq(gs.gangSwapMigratorFor(address(quoteX)), v3Set.mig);

        // No refPool required when QuoteRegistry has a fixed graduation amount
        vm.prank(creator);
        address tok = gs.createGangSwapQuoted("FixedV3", "FV3", "", "", address(quoteX), address(0), G, v3Set.mig);
        (,,,, uint128 gradAmt,,,,,,, address recRef) = p.curves(tok);
        assertEq(gradAmt, 6_000 ether);
        assertEq(recRef, address(0));
    }

    function test_defaultMigratorWorksWithSaltAndAgentWindow() public {
        Pad3VanityDeployer vanity = new Pad3VanityDeployer(address(pad), address(tokenDeployer), address(flyDeployer));
        vm.startPrank(owner);
        quoteRegistry.setQuote(address(quoteX), true, 0);
        m.enableVanity(address(vanity));
        vm.stopPrank();

        bytes memory inner = abi.encodeCall(
            IGangSwapPad.createGangSwapQuoted, ("WrappedV3", "WV3", "", "", address(quoteX), refX, G, v3Set.mig)
        );
        bytes32 hash = vanity.tokenInitCodeHash("WrappedV3", "WV3", "", address(0), 0, 0, false);
        (bytes32 salt,) = Pad3VanitySalt.find(address(vanity), creator, hash);
        bytes memory salted = abi.encodeCall(Pad3Module.createWithSalt, (salt, inner));

        vm.prank(creator);
        address tok = IGangAgentWindow(address(pad)).createWithAgentWindow(30, salted);
        assertEq(uint16(uint160(tok)), 0xabcd);
        assertEq(gs.gangSwapMigratorOf(tok), v3Set.mig);
        assertEq(IGangAgentWindow(address(pad)).agentOpenAt(tok), vm.getBlockTimestamp() + 30 minutes);
    }

    function test_layoutPinnedMultiQuote() public {
        // SLOT+3: defaultMigrator (bytes 0..19) + allowAnyQuote (byte 20)
        // SLOT+4: anyQuoteMinDepthBnb (uint128)
        // SLOT+5: quoteBlocked mapping
        vm.startPrank(owner);
        gs.setGangSwapAnyQuote(true, 33 ether);
        gs.setGangSwapQuoteBlocked(address(quoteY), true);
        vm.stopPrank();

        uint256 base = uint256(Pad3GangSwapStore.SLOT);
        uint256 slot3 = uint256(vm.load(address(pad), bytes32(base + 3)));
        assertEq(address(uint160(slot3)), v3Set.mig);
        assertEq(uint8(slot3 >> 160), 1);

        uint256 slot4 = uint256(vm.load(address(pad), bytes32(base + 4)));
        assertEq(uint128(slot4), 33 ether);

        bytes32 blockedSlot = keccak256(abi.encode(address(quoteY), base + 5));
        assertEq(uint256(vm.load(address(pad), blockedSlot)), 1);
    }

    function test_onlyOwnerGuardsForMultiQuoteAdminEntries() public {
        vm.startPrank(creator);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, creator));
        gs.setGangSwapDefaultMigrator(address(0));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, creator));
        gs.setGangSwapAnyQuote(true, 20 ether);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, creator));
        gs.setGangSwapQuoteBlocked(address(quoteX), true);
        vm.stopPrank();
    }
}
