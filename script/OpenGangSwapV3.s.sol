// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {GangMainnetRefs as M} from "../config/GangDeployRefs.sol";
import {SharedPlatformFeeBucket} from "../src/common/SharedPlatformFeeBucket.sol";
import {QuoteRegistry} from "../src/launchpad-v2/QuoteRegistry.sol";
import {GangLaunchpad3} from "../src/gang/GangLaunchpad3.sol";
import {GangPadRegistry} from "../src/gang/GangPadRegistry.sol";
import {Pad3Module} from "../src/gang/Pad3Module.sol";
import {Pad3VanityDeployer} from "../src/gang/Pad3VanityDeployer.sol";
import {IGangSwapPad} from "../src/gang/interfaces/IGangSwapPad.sol";
import {Pad3VanitySalt} from "./Pad3VanitySalt.sol";
import {IOpenMigrator, IOpenFactory, IOpenFees, IOpenRouter, IOpenWbnb} from "./OpenGangSwap.s.sol";
import {IOpenV2Factory} from "./OpenGangSwapV2.s.sol";

interface IOpenV3Migrator is IOpenMigrator {
    function pairOf(address token) external view returns (address);
}

interface IOpenV3Boost {
    function STEP_GAP() external view returns (uint256);
    function nextStep(address token) external view returns (uint256 quoteIn, bool ready);
    function step(address token) external returns (uint256 quoteIn, uint256 tokensOut);
    function boosts(address token)
        external
        view
        returns (address pair, uint64 lastStepAt, bool quoteIs0, address quote, uint128 v, uint128 left);
}

interface IOpenV3Router is IOpenRouter {
    function factory() external view returns (address);
    function WETH() external view returns (address);
}

interface IOpenV3Fees is IOpenFees {
    function boost() external view returns (address);
    function migrator() external view returns (address);
    function factory() external view returns (address);
    function GRACE() external view returns (uint256);
    function pendingPlatformOf(address quote) external view returns (uint256);
    function creatorFeeOf(address token) external view returns (uint256);
    function windowClosed(address token) external view returns (bool);
    function claim(address token, address to) external returns (uint256);
}

interface IOpenPairFactory {
    function createPair(address tokenA, address tokenB) external returns (address pair);
}

interface IOpenV2PairMint {
    function mint(address to) external returns (uint256);
}

contract RehearsalQuote is ERC20("Rehearsal Quote", "RQT") {
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

/// @title OpenGangSwapV3 — two-step Safe batch generator & rehearsal for Multi-Quote GangSwap v3
/// @notice GANGSWAP_STEP=list: `addLaunchpad(pad)` on GangSwapV3Migrator and `setOperator(fees, true)` on bucket.
///         GANGSWAP_STEP=open: `setGangSwapDefaultMigrator(v3Migrator)` on Pad 3.0 (Phase 1: QuoteRegistry whitelist
///         + refPool dynamic pricing). Rehearses an unlisted -> QuoteRegistry(true, 0) -> refPool create -> graduate ->
///         boost -> router swap -> 70/30 fee claim end-to-end before rolling back and printing Safe Transaction Builder JSON.
/// @dev Env: GANG_PAD3, GANGSWAP_MIGRATOR, GANGSWAP_ROUTER, GANGSWAP_STEP (list|open);
///      optional GANGSWAP_REPLACE=true, DEPLOYER_PRIVATE_KEY (testnet only).
contract OpenGangSwapV3 is Script, StdCheats {
    address internal constant MAINNET_PAD3 = 0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29;
    uint256 internal constant G = 6 ether;

    error Check(string what);

    struct Version {
        address migrator;
        address boost;
        address fees;
        address factory;
        address router;
        address bucket;
    }

    function run() external {
        string memory step = vm.envString("GANGSWAP_STEP");
        bool open = _eq(step, "open");
        if (!open && !_eq(step, "list")) revert Check("GANGSWAP_STEP: list or open");
        runWith(
            vm.envAddress("GANG_PAD3"),
            vm.envAddress("GANGSWAP_MIGRATOR"),
            vm.envAddress("GANGSWAP_ROUTER"),
            open,
            vm.envOr("GANGSWAP_REPLACE", false),
            block.chainid == 97 ? vm.envOr("DEPLOYER_PRIVATE_KEY", uint256(0)) : 0
        );
    }

    function runWith(address pad, address migrator, address router, bool open, bool replace, uint256 pk) public {
        bool mainnet = block.chainid == 56;
        if (!mainnet && block.chainid != 97) revert Check("chain: BSC mainnet or testnet only");
        if (mainnet && pad != MAINNET_PAD3) revert Check("GANG_PAD3 is not the mainnet 3.0 proxy");
        address owner = Ownable(pad).owner();
        if (mainnet && owner != M.OWNER_SAFE) revert Check("pad owner is not the Safe");

        _checkCurrent(pad, migrator, open, replace);
        Version memory v = _version(pad, migrator, router, owner);
        (address[] memory to, bytes[] memory data) = _batch(pad, v, open);
        if (open) _checkOldVersions(pad, v);

        uint256 snap = vm.snapshotState();
        _send(to, data, owner);
        if (!open) {
            vm.prank(owner);
            IGangSwapPad(pad).setGangSwapDefaultMigrator(v.migrator);
        }
        if (IGangSwapPad(pad).gangSwapDefaultMigrator() != v.migrator) revert Check("default migrator not set");
        _rehearse(pad, v, owner);
        if (!vm.revertToState(snap)) revert Check("rollback");
        console.log(
            "checked: wiring, owners, router hash; rehearsed: QuoteRegistry(0)+refPool create, graduate, boost, swap, 70/30 fees"
        );

        if (!mainnet && pk != 0 && vm.addr(pk) == owner) {
            vm.startBroadcast(pk);
            _send(to, data, address(0));
            vm.stopBroadcast();
            console.log(_broadcasting() ? "sent (testnet)" : "simulated only: add --broadcast to send");
            return;
        }
        console.log(
            open
                ? "\n=== Safe batch: open Multi-Quote GangSwap v3 (setGangSwapDefaultMigrator) ==="
                : "\n=== Safe batch: list Multi-Quote GangSwap v3 ==="
        );
        console.log(_json(mainnet, owner, open, to, data));
    }

    function _checkCurrent(address pad, address migrator, bool open, bool replace) internal view {
        (bool ok, bytes memory ret) = pad.staticcall(abi.encodeCall(IGangSwapPad.gangSwapDefaultMigrator, ()));
        if (!ok || ret.length != 32) revert Check("pad does not serve multi-quote GangSwap: upgrade it first");
        address current = abi.decode(ret, (address));
        if (current == address(0)) return;
        if (current == migrator) {
            if (open) revert Check("already open with this default migrator");
            return;
        }
        if (!replace) revert Check("default migrator already set: GANGSWAP_REPLACE=true to replace it");
        _checkOldFees(current);
    }

    function _checkOldVersions(address pad, Version memory v) internal view {
        GangLaunchpad3 p = GangLaunchpad3(payable(pad));
        address last;
        uint256 n = p.tokenCount();
        for (uint256 i; i < n; i++) {
            address own = IGangSwapPad(pad).gangSwapMigratorOf(p.allTokens(i));
            if (own == address(0) || own == last || own == v.migrator) continue;
            last = own;
            _checkOldFees(own);
        }
    }

    function _checkOldFees(address migrator) internal view {
        address fees = IOpenFactory(IOpenMigrator(migrator).factory()).fees();
        if (!SharedPlatformFeeBucket(IOpenFees(fees).bucket()).operators(fees)) {
            revert Check("an older version's fee contract is no bucket operator");
        }
    }

    function _version(address pad, address migrator, address router, address owner)
        internal
        returns (Version memory v)
    {
        GangLaunchpad3 p = GangLaunchpad3(payable(pad));
        if (migrator.code.length == 0 || router.code.length == 0) revert Check("GANGSWAP_MIGRATOR / GANGSWAP_ROUTER");
        IOpenV3Migrator m = IOpenV3Migrator(migrator);
        v.migrator = migrator;
        v.router = router;
        v.factory = m.factory();
        v.boost = m.boost();
        v.fees = IOpenFactory(v.factory).fees();
        v.bucket = IOpenFees(v.fees).bucket();

        if (v.bucket != address(p.platformBucket())) revert Check("fee bucket is not the pad's");
        if (Ownable(migrator).owner() != owner || Ownable(v.bucket).owner() != owner) {
            revert Check("pad, migrator and fee bucket must share the same owner");
        }
        if (
            Ownable2Step(pad).pendingOwner() != address(0) || Ownable2Step(migrator).pendingOwner() != address(0)
                || _pending(v.bucket) != address(0)
        ) revert Check("ownership transfer pending");
        if (m.quote() != address(0) || !m.wired()) revert Check("migrator must be wired multi-quote (quote == 0)");

        _sameRuntimeCode(
            migrator,
            "gangswap/out/GangSwapV3Migrator.sol/GangSwapV3Migrator.json",
            abi.encode(owner, v.factory, v.boost)
        );
        _sameRuntimeCode(
            v.boost, "gangswap/out/GangSwapV3Boost.sol/GangSwapV3Boost.json", abi.encode(migrator, v.factory)
        );
        _sameRuntimeCode(
            v.fees,
            "gangswap/out/GangSwapV3Fees.sol/GangSwapV3Fees.json",
            abi.encode(v.factory, migrator, v.bucket, v.boost)
        );
        _sameRuntimeCode(
            v.factory, "gangswap/out/GangSwapV2Pair.sol/GangSwapV2Factory.json", abi.encode(migrator, v.fees)
        );
        _sameRuntimeCode(
            router, "gangswap/out/GangSwapV2Router.sol/GangSwapV2Router.json", abi.encode(v.factory, p.wbnb())
        );

        IOpenV3Fees fees = IOpenV3Fees(v.fees);
        if (fees.boost() != v.boost || fees.migrator() != migrator || fees.factory() != v.factory) {
            revert Check("fees wiring");
        }
        if (IOpenV3Router(router).factory() != v.factory || IOpenV3Router(router).WETH() != p.wbnb()) {
            revert Check("router factory / WETH");
        }
        bytes memory needle = abi.encodePacked(hex"7f", IOpenV2Factory(v.factory).INIT_CODE_PAIR_HASH());
        if (_count(router.code, needle) != 1) revert Check("router init code hash");
        address[] memory pads = GangPadRegistry(address(p.padRegistry())).pads();
        for (uint256 i; i < pads.length; i++) {
            if (pads[i] != pad && m.launchpads(pads[i])) revert Check("migrator lists another registered pad");
        }
        if (!m.launchpads(pad) && IOpenFactory(v.factory).allPairsLength() != 0) {
            revert Check("factory already has pairs before listing");
        }
    }

    function _sameRuntimeCode(address live, string memory artifact, bytes memory ctorArgs) internal {
        uint256 snap = vm.snapshotState();
        address ref = deployCode(artifact, ctorArgs);
        bool same = live.codehash == ref.codehash;
        if (!vm.revertToState(snap)) revert Check("code check rollback");
        if (!same) revert Check(string.concat("runtime code mismatch: ", artifact));
    }

    function _batch(address pad, Version memory v, bool open)
        internal
        view
        returns (address[] memory to, bytes[] memory data)
    {
        if (open) {
            if (!IOpenMigrator(v.migrator).launchpads(pad)) revert Check("list step missing: addLaunchpad");
            if (!SharedPlatformFeeBucket(v.bucket).operators(v.fees)) revert Check("list step missing: setOperator");
            to = new address[](1);
            data = new bytes[](1);
            to[0] = pad;
            data[0] = abi.encodeCall(IGangSwapPad.setGangSwapDefaultMigrator, (v.migrator));
            return (to, data);
        }
        bool needPad = !IOpenMigrator(v.migrator).launchpads(pad);
        bool needOp = !SharedPlatformFeeBucket(v.bucket).operators(v.fees);
        uint256 n = (needPad ? 1 : 0) + (needOp ? 1 : 0);
        if (n == 0) revert Check("list step already done");
        to = new address[](n);
        data = new bytes[](n);
        uint256 i;
        if (needPad) {
            to[i] = v.migrator;
            data[i++] = abi.encodeCall(IOpenMigrator.addLaunchpad, (pad));
        }
        if (needOp) {
            to[i] = v.bucket;
            data[i++] = abi.encodeCall(SharedPlatformFeeBucket.setOperator, (v.fees, true));
        }
    }

    function _rehearse(address pad, Version memory v, address owner) internal {
        GangLaunchpad3 p = GangLaunchpad3(payable(pad));
        address wbnb = p.wbnb();
        RehearsalQuote rq = new RehearsalQuote();
        address refPool = IOpenPairFactory(p.pairFactory()).createPair(address(rq), wbnb);
        rq.mint(refPool, 10_000 ether);
        address lpSeeder = makeAddr("gs-v3-rehearsal-lp");
        vm.deal(lpSeeder, 10 ether);
        vm.startPrank(lpSeeder);
        IOpenWbnb(wbnb).deposit{value: 10 ether}();
        if (!IERC20(wbnb).transfer(refPool, 10 ether)) revert Check("rehearsal: wbnb transfer");
        IOpenV2PairMint(refPool).mint(lpSeeder);
        vm.stopPrank();

        vm.startPrank(owner);
        p.setAgentGate(false, address(p.agentIdRegistry()));
        p.setWalletCapEnabled(false);
        vm.stopPrank();
        QuoteRegistry qr = p.quoteRegistry();
        address qrOwner = Ownable(address(qr)).owner();
        vm.prank(qrOwner);
        qr.setQuote(address(rq), true, 0);

        address creator = makeAddr("gs-v3-rehearsal-creator");
        address buyer = makeAddr("gs-v3-rehearsal-buyer");
        rq.mint(buyer, 20_000 ether);
        vm.prank(buyer);
        rq.approve(pad, type(uint256).max);

        bytes memory createData = abi.encodeCall(
            IGangSwapPad.createGangSwapQuoted, ("RehearsalV3", "RV3", "", "", address(rq), refPool, G, v.migrator)
        );
        address vanity = Pad3Module(payable(pad)).vanityDeployer();
        address token;
        if (vanity != address(0)) {
            bytes32 hash =
                Pad3VanityDeployer(vanity).tokenInitCodeHash("RehearsalV3", "RV3", "", address(0), 0, 0, false);
            (bytes32 salt,) = Pad3VanitySalt.find(vanity, creator, hash);
            vm.prank(creator, creator);
            token = Pad3Module(payable(pad)).createWithSalt(salt, createData);
        } else {
            vm.prank(creator, creator);
            token = IGangSwapPad(pad)
                .createGangSwapQuoted("RehearsalV3", "RV3", "", "", address(rq), refPool, G, v.migrator);
        }
        vm.prank(buyer, buyer);
        p.buy(token, 10_000 ether, 0);

        address pair = IOpenV3Migrator(v.migrator).pairOf(token);
        if (pair == address(0) || IOpenFactory(v.factory).getPair(token, address(rq)) != pair) {
            revert Check("rehearsal: graduation pair");
        }

        IOpenV3Boost boost = IOpenV3Boost(v.boost);
        for (uint256 i; i < 200; i++) {
            (,,,,, uint128 left) = boost.boosts(token);
            if (left == 0) break;
            (, bool ready) = boost.nextStep(token);
            if (!ready) vm.warp(vm.getBlockTimestamp() + boost.STEP_GAP());
            boost.step(token);
        }
        (,,,,, uint128 rem) = boost.boosts(token);
        if (rem != 0) revert Check("rehearsal: boost unfinished");

        IOpenV3Fees fees = IOpenV3Fees(v.fees);
        vm.warp(vm.getBlockTimestamp() + fees.GRACE() + 1);
        fees.collect(pair);
        if (!fees.windowClosed(token)) revert Check("rehearsal: window did not close");

        // Post-window trade and 70/30 fee check
        address trader = makeAddr("gs-v3-rehearsal-trader");
        rq.mint(trader, 100 ether);
        address[] memory path = new address[](2);
        path[0] = address(rq);
        path[1] = token;
        vm.startPrank(trader);
        rq.approve(v.router, 100 ether);
        IOpenRouter(v.router).swapExactTokensForTokens(100 ether, 1, path, trader, vm.getBlockTimestamp());
        vm.stopPrank();

        uint256 bucketBefore = SharedPlatformFeeBucket(v.bucket).accruedQuote(address(rq));
        vm.prank(creator);
        uint256 claimed = fees.claim(token, creator);
        if (
            claimed != 0.7 ether
                || SharedPlatformFeeBucket(v.bucket).accruedQuote(address(rq)) - bucketBefore != 0.3 ether
        ) {
            revert Check("rehearsal: 70/30 fee split");
        }
    }

    function _send(address[] memory to, bytes[] memory data, address asSender) internal {
        for (uint256 i; i < to.length; i++) {
            if (asSender != address(0)) vm.prank(asSender);
            (bool ok, bytes memory r) = to[i].call(data[i]);
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(r, 32), mload(r))
                }
            }
        }
    }

    function _pending(address target) internal view returns (address) {
        (bool ok, bytes memory r) = target.staticcall(abi.encodeCall(Ownable2Step.pendingOwner, ()));
        return ok && r.length == 32 ? abi.decode(r, (address)) : address(0);
    }

    function _broadcasting() internal view returns (bool) {
        return vm.isContext(VmSafe.ForgeContext.ScriptBroadcast);
    }

    function _eq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }

    function _count(bytes memory hay, bytes memory needle) internal pure returns (uint256 n) {
        for (uint256 i; i + needle.length <= hay.length; i++) {
            uint256 j;
            while (j < needle.length && hay[i + j] == needle[j]) j++;
            if (j == needle.length) n++;
        }
    }

    function _json(bool mainnet, address owner, bool open, address[] memory to, bytes[] memory data)
        internal
        pure
        returns (string memory)
    {
        string memory txs = "[";
        for (uint256 i; i < to.length; i++) {
            if (i > 0) txs = string.concat(txs, ",");
            txs =
                string.concat(txs, '{"to":"', vm.toString(to[i]), '","value":"0","data":"', vm.toString(data[i]), '"}');
        }
        txs = string.concat(txs, "]");
        return string.concat(
            '{"version":"1.0","chainId":"',
            mainnet ? "56" : "97",
            '","meta":{"name":"',
            open ? "Open Multi-Quote GangSwap v3" : "List Multi-Quote GangSwap v3",
            '","createdFromSafeAddress":"',
            vm.toString(owner),
            '"},"transactions":',
            txs,
            "}"
        );
    }
}
