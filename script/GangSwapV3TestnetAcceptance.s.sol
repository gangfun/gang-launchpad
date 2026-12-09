// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {QuoteRegistry} from "../src/launchpad-v2/QuoteRegistry.sol";
import {SharedPlatformFeeBucket} from "../src/common/SharedPlatformFeeBucket.sol";
import {GangLaunchpad3} from "../src/gang/GangLaunchpad3.sol";
import {Pad3Module} from "../src/gang/Pad3Module.sol";
import {Pad3VanityDeployer} from "../src/gang/Pad3VanityDeployer.sol";
import {IGangSwapPad} from "../src/gang/interfaces/IGangSwapPad.sol";
import {IGangAgentWindow} from "../src/gang/interfaces/IGangAgentWindow.sol";
import {Pad3VanitySalt} from "./Pad3VanitySalt.sol";
import {IOpenFactory, IOpenRouter} from "./OpenGangSwap.s.sol";
import {IOpenV3Migrator, IOpenV3Boost, IOpenV3Fees} from "./OpenGangSwapV3.s.sol";

contract ChapelV3QuoteToken is ERC20 {
    constructor(string memory name_, string memory symbol_, address to, uint256 supply) ERC20(name_, symbol_) {
        _mint(to, supply);
    }
}

/// @title GangSwapV3TestnetAcceptance — chain 97 end-to-end acceptance for shared Multi-Quote GangSwap v3
/// @notice Deploys two independent test ERC-20 quotes, launches & graduates one abcd token per quote through the
///         shared GangSwap v3 defaultMigrator, runs boost steps, trades both quotes through the shared router,
///         collects per-quote platform fees into SharedPlatformFeeBucket, verifies per-quote emergency blocking,
///         and cleans up the test QuoteRegistry entries.
/// @dev Env: DEPLOYER_PRIVATE_KEY, GANG_PAD3, GANGSWAP_ROUTER.
contract GangSwapV3TestnetAcceptance is Script {
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;
    uint256 internal constant TIER = 6 ether;

    struct Ctx {
        address signer;
        GangLaunchpad3 pad;
        IGangSwapPad gs;
        QuoteRegistry qr;
        SharedPlatformFeeBucket bucket;
        address v3Mig;
        address v3Factory;
        address v3Boost;
        address v3Fees;
        address v3Router;
        address vanity;
    }

    function run() external {
        require(block.chainid == 97, "chain 97 only");
        uint256 pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        Ctx memory c = _ctx(vm.addr(pk), vm.envAddress("GANG_PAD3"), vm.envAddress("GANGSWAP_ROUTER"));

        bool hadCap = c.pad.walletCapEnabled();
        vm.startBroadcast(pk);
        if (hadCap) c.pad.setWalletCapEnabled(false);
        ChapelV3QuoteToken qA = new ChapelV3QuoteToken("Chapel V3 Quote A", "CV3QA", c.signer, 10_000 ether);
        ChapelV3QuoteToken qB = new ChapelV3QuoteToken("Chapel V3 Quote B", "CV3QB", c.signer, 10_000 ether);

        c.qr.setQuote(address(qA), true, 150 ether);
        c.qr.setQuote(address(qB), true, 300 ether);
        require(c.gs.gangSwapMigratorFor(address(qA)) == c.v3Mig, "qA migrator");
        require(c.gs.gangSwapMigratorFor(address(qB)) == c.v3Mig, "qB migrator");

        address tokA = _createVanity(c, "V3 Accept A", "V3AA", address(qA));
        address tokB = _createVanity(c, "V3 Accept B", "V3AB", address(qB));
        require(c.gs.gangSwapMigratorOf(tokA) == c.v3Mig, "tokA migrator");
        require(c.gs.gangSwapMigratorOf(tokB) == c.v3Mig, "tokB migrator");

        qA.approve(address(c.pad), type(uint256).max);
        qB.approve(address(c.pad), type(uint256).max);
        c.pad.buy(tokA, 70 ether, 0);
        c.pad.buy(tokB, 140 ether, 0);

        address pairA = _checkGraduated(c, tokA, address(qA));
        address pairB = _checkGraduated(c, tokB, address(qB));

        IOpenV3Boost(c.v3Boost).step(tokA);
        IOpenV3Boost(c.v3Boost).step(tokB);
        require(IERC20(tokA).balanceOf(DEAD) > 0 && IERC20(tokB).balanceOf(DEAD) > 0, "boost burn");

        _swap(c.v3Router, address(qA), tokA, 10 ether, c.signer);
        _swap(c.v3Router, address(qB), tokB, 20 ether, c.signer);

        IOpenV3Fees(c.v3Fees).collect(pairA);
        IOpenV3Fees(c.v3Fees).collect(pairB);
        uint256 accA = c.bucket.accruedQuote(address(qA));
        uint256 accB = c.bucket.accruedQuote(address(qB));
        require(accA > 0 && accB > 0, "bucket per-quote accrual");

        c.gs.setGangSwapQuoteBlocked(address(qA), true);
        require(c.gs.gangSwapMigratorFor(address(qA)) == address(0), "qA block failed");
        require(c.gs.gangSwapMigratorFor(address(qB)) == c.v3Mig, "qB affected by qA block");

        c.gs.setGangSwapQuoteBlocked(address(qA), false);
        c.qr.setQuote(address(qA), false, 0);
        c.qr.setQuote(address(qB), false, 0);
        if (hadCap) c.pad.setWalletCapEnabled(true);
        vm.stopBroadcast();

        console.log("quoteA", address(qA));
        console.log("quoteB", address(qB));
        console.log("tokA  ", tokA);
        console.log("tokB  ", tokB);
        console.log("pairA ", pairA);
        console.log("pairB ", pairB);
        console.log("accA  ", accA);
        console.log("accB  ", accB);
    }

    function _ctx(address signer, address padAddr, address router) internal view returns (Ctx memory c) {
        c.signer = signer;
        c.pad = GangLaunchpad3(payable(padAddr));
        c.gs = IGangSwapPad(padAddr);
        c.qr = c.pad.quoteRegistry();
        c.bucket = c.pad.platformBucket();
        c.v3Mig = c.gs.gangSwapDefaultMigrator();
        require(c.v3Mig != address(0), "default migrator not open");
        c.v3Factory = IOpenV3Migrator(c.v3Mig).factory();
        c.v3Boost = IOpenV3Migrator(c.v3Mig).boost();
        c.v3Fees = IOpenFactory(c.v3Factory).fees();
        c.v3Router = router;
        c.vanity = Pad3Module(payable(padAddr)).vanityDeployer();
    }

    function _createVanity(Ctx memory c, string memory name, string memory sym, address quote)
        internal
        returns (address tok)
    {
        bytes memory inner = abi.encodeCall(
            IGangSwapPad.createGangSwapQuoted, (name, sym, "", "", quote, address(0), TIER, c.v3Mig)
        );
        if (c.vanity != address(0)) {
            bytes32 h = Pad3VanityDeployer(c.vanity).tokenInitCodeHash(name, sym, "", address(0), 0, 0, false);
            (bytes32 salt,) = Pad3VanitySalt.find(c.vanity, c.signer, h);
            bytes memory salted = abi.encodeCall(Pad3Module.createWithSalt, (salt, inner));
            tok = IGangAgentWindow(address(c.pad)).createWithAgentWindow(30, salted);
            require(uint16(uint160(tok)) == 0xabcd, "vanity suffix");
        } else {
            tok = IGangAgentWindow(address(c.pad)).createWithAgentWindow(30, inner);
        }
    }

    function _checkGraduated(Ctx memory c, address tok, address quote) internal view returns (address pair) {
        (uint8 st, address q, address p,,) = c.pad.getTokenInfo(tok);
        require(st == 4 && q == quote && p != address(0), "not graduated to GangSwap");
        pair = IOpenV3Migrator(c.v3Mig).pairOf(tok);
        require(pair == p && IOpenFactory(c.v3Factory).getPair(tok, quote) == pair, "pair mismatch");
    }

    function _swap(address router, address quote, address tok, uint256 amountIn, address to) internal {
        IERC20(quote).approve(router, amountIn);
        address[] memory path = new address[](2);
        path[0] = quote;
        path[1] = tok;
        IOpenRouter(router).swapExactTokensForTokens(amountIn, 1, path, to, block.timestamp + 600);
    }
}
