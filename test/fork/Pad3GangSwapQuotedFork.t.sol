// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {ITransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {GangMainnetRefs as M} from "../../config/GangDeployRefs.sol";
import {GangLaunchpad3} from "../../src/gang/GangLaunchpad3.sol";
import {Pad3Module} from "../../src/gang/Pad3Module.sol";
import {PadCommon} from "../../src/gang/PadCommon.sol";
import {IGangSwapPad} from "../../src/gang/interfaces/IGangSwapPad.sol";
import {Pad3VanityDeployer} from "../../src/gang/Pad3VanityDeployer.sol";
import {Pad3VanitySalt} from "../../script/Pad3VanitySalt.sol";
import {Pad3Impl} from "../../script/Pad3Impl.sol";
import {UpgradeGangLaunchpad3} from "../../script/UpgradeGangLaunchpad3.s.sol";
import {GangRouterDeployLib as R} from "../../script/GangRouterDeployLib.sol";
import {QuoteRegistry} from "../../src/launchpad-v2/QuoteRegistry.sol";
import {IOpenBoost, IOpenFactory, IOpenMigrator, IOpenRouter} from "../../script/OpenGangSwap.s.sol";
import {IOpenV2Fees, IOpenV2Pair} from "../../script/OpenGangSwapV2.s.sol";
import {OpenGangSwapV2Harness, GangSwapSet} from "../gang3/OpenGangSwapV2.t.sol";

contract QuotedPadUpgradeHarness is UpgradeGangLaunchpad3 {
    function nextImplementation(GangLaunchpad3 p) external returns (address impl) {
        bool hasFly;
        (hasFly, _fly) = Pad3Impl.flyDepsOf(p);
        require(hasFly, "fly dependencies");
        return _newImpl(p);
    }
}

/// @notice The real pad, quote token, and registry on a local fork. No broadcast.
contract Pad3GangSwapQuotedForkTest is Test {
    address internal constant PAD = 0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29;
    address internal constant ARENA_IMPL = 0x7748872d359aaf29F029863344359888cB2dbD0A;
    address internal constant GANG = 0x0c6302401aa5325C2E36F170f52C00B1d220B405;
    uint256 internal constant FIXED_GRAD = 12_000_000 ether;
    uint256 internal constant G = 6 ether;

    GangLaunchpad3 internal constant P = GangLaunchpad3(payable(PAD));
    IGangSwapPad internal constant GS = IGangSwapPad(PAD);

    function test_fork_upgradeAndGraduateTradeAndClaimInGang() public {
        string memory rpc = vm.envOr("GANG_QUOTE_FORK_RPC", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);
        emit log_named_uint("fork block", vm.getBlockNumber());
        assertEq(block.chainid, 56);
        assertEq(P.owner(), M.OWNER_SAFE);
        uint256 n = P.tokenCount();
        address wbnbVersion = GS.gangSwapMigrator();
        assertTrue(wbnbVersion != address(0));
        (address[4] memory samples, bytes32[4] memory records) = _sample();

        _upgrade();

        assertEq(P.owner(), M.OWNER_SAFE);
        assertEq(P.tokenCount(), n);
        assertEq(GS.gangSwapMigrator(), wbnbVersion);
        assertEq(GS.gangSwapMigratorFor(P.wbnb()), wbnbVersion);
        for (uint256 i; i < samples.length; ++i) {
            assertEq(_record(samples[i]), records[i]);
        }
        assertEq(GS.gangSwapMigratorFor(GANG), address(0));
        GangSwapSet memory s = _openGang();
        address who = makeAddr("quoted fork creator");
        vm.mockCall(address(P.agentIdRegistry()), abi.encodeCall(IERC721.balanceOf, (who)), abi.encode(uint256(1)));
        vm.prank(M.OWNER_SAFE);
        P.setWalletCapEnabled(false);

        address t = _create(who, s.mig);
        (address pair, uint256 target) = _graduate(who, t, s);
        _tradeAndClaim(s, pair, t, who, target / 6);

        assertEq(GS.gangSwapMigrator(), wbnbVersion);
        assertEq(GS.gangSwapMigratorFor(GANG), s.mig);
        assertEq(P.tokenCount(), n + 1);
        for (uint256 i; i < samples.length; ++i) {
            assertEq(_record(samples[i]), records[i]);
        }
    }

    function _upgrade() internal {
        address prev = R.implementationOf(PAD);
        assertEq(prev, ARENA_IMPL);
        ProxyAdmin admin = ProxyAdmin(R.adminOf(PAD));
        assertEq(admin.owner(), M.OWNER_SAFE);
        address next = new QuotedPadUpgradeHarness().nextImplementation(P);
        assertTrue(next != prev);
        address module = GangLaunchpad3(payable(next)).module();
        assertGt(Pad3Module(payable(module)).gangSwapModule().code.length, 0);
        vm.prank(M.OWNER_SAFE);
        admin.upgradeAndCall(ITransparentUpgradeableProxy(PAD), next, "");
        assertEq(R.implementationOf(PAD), next);
    }

    function _sample() internal view returns (address[4] memory tokens, bytes32[4] memory records) {
        // Existing curve, fair, flywheel and GangSwap tokens from the pad's token list.
        uint256[4] memory indices = [uint256(1176), 960, 1, 1172];
        for (uint256 i; i < tokens.length; ++i) {
            tokens[i] = P.allTokens(indices[i]);
            assertEq(P.kindOf(tokens[i]), i + 1);
            records[i] = _record(tokens[i]);
        }
        assertTrue(GS.gangSwapMigratorOf(tokens[3]) != address(0));
    }

    function _record(address t) internal view returns (bytes32) {
        (bool okCurve, bytes memory curve) = PAD.staticcall(abi.encodeCall(P.curves, (t)));
        (bool okSale, bytes memory sale) = PAD.staticcall(abi.encodeCall(P.sales, (t)));
        (bool okInfo, bytes memory info) = PAD.staticcall(abi.encodeCall(P.getTokenInfo, (t)));
        assertTrue(okCurve && okSale && okInfo);
        return keccak256(
            abi.encode(
                curve,
                sale,
                info,
                P.kindOf(t),
                P.logoURIOf(t),
                P.tokenVersionOf(t),
                P.creatorFeeOf(t),
                P.gradTargetOf(t),
                GS.gangSwapMigratorOf(t)
            )
        );
    }

    function _openGang() internal returns (GangSwapSet memory s) {
        s = new OpenGangSwapV2Harness().deploySet(M.OWNER_SAFE, GANG, address(P.platformBucket()));
        QuoteRegistry quotes = P.quoteRegistry();
        vm.prank(quotes.owner());
        quotes.setQuote(GANG, true, FIXED_GRAD);
        vm.startPrank(M.OWNER_SAFE);
        IOpenMigrator(s.mig).addLaunchpad(PAD);
        P.platformBucket().setOperator(s.fees, true);
        GS.setGangSwapMigratorFor(GANG, s.mig);
        vm.stopPrank();
    }

    function _create(address who, address mig) internal returns (address t) {
        Pad3Module m = Pad3Module(payable(PAD));
        bytes memory data =
            abi.encodeCall(IGangSwapPad.createGangSwapQuoted, ("Quoted fork", "GQF", "", "", GANG, address(0), G, mig));
        address f = m.vanityDeployer();
        assertTrue(f != address(0));
        bytes32 hash = Pad3VanityDeployer(f).tokenInitCodeHash("Quoted fork", "GQF", "", address(0), 0, 0, false);
        (bytes32 salt,) = Pad3VanitySalt.find(f, who, hash);
        vm.prank(who, who);
        t = m.createWithSalt(salt, data);
        assertEq(P.kindOf(t), 4);
        assertEq(GS.gangSwapMigratorOf(t), mig);
        (address registered, uint8 kind) = P.padRegistry().lookup(t);
        assertEq(registered, PAD);
        assertEq(kind, 4);
    }

    function _graduate(address who, address t, GangSwapSet memory s) internal returns (address pair, uint256 target) {
        (,,,, uint128 locked,,,,,,, address ref) = P.curves(t);
        uint256 fixedGrad = P.quoteRegistry().graduationAmount(GANG);
        assertEq(fixedGrad, FIXED_GRAD);
        target = fixedGrad * G / PadCommon.REF_BNB;
        assertEq(locked, target);
        assertEq(ref, address(0));
        deal(GANG, who, target * 3);
        vm.startPrank(who, who);
        IERC20(GANG).approve(PAD, target * 2);
        P.buy(t, target * 2, 0);
        vm.stopPrank();
        (uint8 status, address quote, address recordedPair,,) = P.getTokenInfo(t);
        assertEq(status, 4);
        assertEq(quote, GANG);
        pair = IOpenFactory(s.factory).getPair(t, GANG);
        assertTrue(pair != address(0));
        assertEq(pair, recordedPair);
    }

    function _tradeAndClaim(GangSwapSet memory s, address pair, address t, address who, uint256 amount) internal {
        IOpenBoost boost = IOpenBoost(s.boost);
        (uint256 spent, uint256 burned) = boost.step(t);
        assertGt(spent, 0);
        assertGt(burned, 0);
        (, uint64 at,,, uint128 left) = boost.boosts(t);
        while (left > 0) {
            vm.warp(uint256(at) + 8);
            boost.step(t);
            (, at,,, left) = boost.boosts(t);
        }

        IOpenV2Fees fees = IOpenV2Fees(s.fees);
        vm.warp(uint256(at) + fees.GRACE());
        uint256 bought = _swap(s.router, GANG, t, amount, who);
        assertGt(fees.collect(pair), 0);
        assertEq(fees.creatorFeeOf(t), 0);
        assertTrue(fees.windowClosed(t));

        _swap(s.router, t, GANG, bought, who);
        uint256 accrued = IOpenV2Pair(pair).feeAccrued();
        uint256 expected = accrued * 7_000 / 10_000;
        assertGt(expected, 0);
        uint256 had = IERC20(GANG).balanceOf(who);
        vm.prank(who);
        assertEq(fees.claim(t, who), expected);
        assertEq(IERC20(GANG).balanceOf(who) - had, expected);
    }

    function _swap(address router, address input, address output, uint256 amount, address who)
        internal
        returns (uint256 got)
    {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (input, output);
        uint256 before = IERC20(output).balanceOf(who);
        vm.startPrank(who, who);
        IERC20(input).approve(router, amount);
        IOpenRouter(router).swapExactTokensForTokens(amount, 1, path, who, vm.getBlockTimestamp());
        vm.stopPrank();
        got = IERC20(output).balanceOf(who) - before;
        assertGt(got, 0);
    }
}
