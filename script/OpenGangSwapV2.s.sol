// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {GangMainnetRefs as M} from "../config/GangDeployRefs.sol";
import {SharedPlatformFeeBucket} from "../src/common/SharedPlatformFeeBucket.sol";
import {GangLaunchpad3} from "../src/gang/GangLaunchpad3.sol";
import {GangPadRegistry} from "../src/gang/GangPadRegistry.sol";
import {Pad3Module} from "../src/gang/Pad3Module.sol";
import {Pad3GangSwapStore} from "../src/gang/Pad3GangSwapStore.sol";
import {Pad3VanityDeployer} from "../src/gang/Pad3VanityDeployer.sol";
import {IGangSwapPad} from "../src/gang/interfaces/IGangSwapPad.sol";
import {Pad3VanitySalt} from "./Pad3VanitySalt.sol";

import {IOpenMigrator, IOpenFactory, IOpenFees, IOpenBoost, IOpenRouter, IOpenWbnb} from "./OpenGangSwap.s.sol";

interface IOpenV2Factory is IOpenFactory {
    function INIT_CODE_PAIR_HASH() external view returns (bytes32);
}

interface IOpenV2Pair {
    function feeAccrued() external view returns (uint256);
}

interface IOpenV2Fees is IOpenFees {
    function boost() external view returns (address);
    function migrator() external view returns (address);
    function factory() external view returns (address);
    function quote() external view returns (address);
    function GRACE() external view returns (uint256);
    function creatorFeeOf(address token) external view returns (uint256);
    function windowClosed(address token) external view returns (bool);
    function claim(address token, address to) external returns (uint256);
}

/// @title OpenGangSwapV2: the two owner batches that open GangSwap v2 on GangLaunchpad 3.0
/// @notice GANGSWAP_STEP=list: `addLaunchpad(pad)` on the migrator and the fee contract as an operator of the fee bucket
///         (whichever is missing). GANGSWAP_STEP=open: set the quote's migrator for new tokens; refused
///         unless the list step is on chain. Open only once the GangSwap v2 integrations are ready (not checked here).
///         Before anything is printed or sent:
///         - the deployed migrator, boost, fees, factory and router are this build's code, byte for byte (references
///           deployed here from gangswap/out with the same constructor arguments) and were created with this build's
///           creation code and those arguments, point at each other, and take the selected quote and the pad's fee bucket; every owner
///           is the same account (mainnet: the Safe), nothing pending; the migrator lists no other registered pad;
///         - open: every older version with tokens keeps its fee contract as a bucket operator;
///         - both steps rehearse creation, registry lookup, graduation, boost and swaps at the router quote. The bucket
///           gets all fees through the closing collection. Later claims pay 70% to the creator, rounded down. Gate and
///           wallet cap are switched off for the rehearsal only; all of it is rolled back.
///         Then a Safe batch (mainnet, or testnet when the deploy wallet is not the owner), or sent (testnet).
/// @dev Env: GANG_PAD3, GANGSWAP_MIGRATOR, GANGSWAP_ROUTER, GANGSWAP_STEP, GANGSWAP_DEPLOY_TXS (DeployGangSwapV2's five
///      transactions, in its order: migrator,boost,fees,factory,router); GANGSWAP_REPLACE=true to replace a version
///      already set (its fee contract must stay a bucket operator); DEPLOYER_PRIVATE_KEY on testnet only.
///      Optional GANGSWAP_QUOTE defaults to the pad's WBNB. Other quotes require a fixed graduation amount
///      in the pad's QuoteRegistry. The rehearsal does not supply a reference pool.
///      `forge build --root gangswap --force` first, from a clean checkout. Mainnet batches: re-run right before the Safe signs.
contract OpenGangSwapV2 is Script, StdCheats {
    /// @dev The mainnet GangLaunchpad 3.0 proxy.
    address internal constant MAINNET_PAD3 = 0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29;
    uint256 internal constant G = 6 ether;

    /// @dev Pins the five v2 creation bytecodes via `_buildHash`. The test prints the hash of the rebuilt artifacts.
    bytes32 internal constant BUILD = 0x963d320d70a7dbe37172cb138de6bcbb39466373e91b94348c75cebde35f77d3;

    /// @dev GANGSWAP_DEPLOY_TXS, in `_sameCode`'s order.
    bytes32[5] internal _txs;

    error Check(string what);

    struct Version {
        address migrator;
        address boost;
        address fees;
        address factory;
        address router;
        address bucket;
        address quote;
    }

    function run() external {
        string memory step = vm.envString("GANGSWAP_STEP");
        bool open = _eq(step, "open");
        if (!open && !_eq(step, "list")) revert Check("GANGSWAP_STEP: list or open");
        bytes32[] memory txs = vm.envBytes32("GANGSWAP_DEPLOY_TXS", ",");
        if (txs.length != 5) revert Check("GANGSWAP_DEPLOY_TXS: migrator,boost,fees,factory,router");
        for (uint256 i; i < 5; i++) {
            _txs[i] = txs[i];
        }
        runWith(
            vm.envAddress("GANG_PAD3"),
            vm.envAddress("GANGSWAP_MIGRATOR"),
            vm.envAddress("GANGSWAP_ROUTER"),
            open,
            vm.envOr("GANGSWAP_REPLACE", false),
            block.chainid == 97 ? vm.envOr("DEPLOYER_PRIVATE_KEY", uint256(0)) : 0,
            vm.envOr("GANGSWAP_QUOTE", address(0))
        );
    }

    /// @dev `run` with its inputs passed in (tests: no process-wide env between parallel tests).
    function runWith(address pad, address migrator, address router, bool open, bool replace, uint256 pk) public {
        runWith(pad, migrator, router, open, replace, pk, address(0));
    }

    function runWith(address pad, address migrator, address router, bool open, bool replace, uint256 pk, address quote)
        public
    {
        bool mainnet = block.chainid == 56;
        if (!mainnet && block.chainid != 97) revert Check("chain: BSC mainnet or testnet only");
        if (mainnet && pad != MAINNET_PAD3) revert Check("GANG_PAD3 is not the mainnet 3.0 proxy");
        address owner = Ownable(pad).owner();
        if (mainnet && owner != M.OWNER_SAFE) revert Check("pad owner is not the Safe");
        GangLaunchpad3 p = GangLaunchpad3(payable(pad));
        address wbnb = p.wbnb();
        if (quote == address(0)) quote = wbnb;
        if (quote != wbnb && p.quoteRegistry().graduationAmount(quote) == 0) {
            revert Check("GANGSWAP_QUOTE needs a fixed graduation amount in the QuoteRegistry");
        }
        if (_buildHash() != BUILD) revert Check("gangswap/out is not this commit's build");
        _checkCurrent(pad, quote, migrator, open, replace);
        Version memory v = _version(pad, migrator, router, owner, quote);
        (address[] memory to, bytes[] memory data) = _batch(pad, v, open);
        if (open) _checkOldVersions(pad, v);

        uint256 snap = vm.snapshotState();
        _send(to, data, owner);
        if (!open) {
            bytes memory setData = _setMigratorData(pad, v);
            vm.prank(owner);
            (bool ok, bytes memory result) = pad.call(setData);
            if (!ok) {
                assembly ("memory-safe") { revert(add(result, 32), mload(result)) }
            }
        }
        _checkOpen(pad, v);
        _rehearse(pad, v, owner);
        if (!vm.revertToState(snap)) revert Check("rollback");
        console.log("checked: code, wiring, owners; rehearsed: create, graduate, boost, router, fees");

        if (!mainnet && pk != 0 && vm.addr(pk) == owner) {
            vm.startBroadcast(pk);
            _send(to, data, address(0));
            vm.stopBroadcast();
            if (open) _checkOpen(pad, v);
            console.log(_broadcasting() ? "sent (testnet)" : "simulated only: add --broadcast to send");
            return;
        }
        console.log(
            open
                ? (v.quote == GangLaunchpad3(payable(pad)).wbnb()
                        ? "\n=== Safe batch: open GangSwap v2 (setGangSwapMigrator, effective at once) ==="
                        : "\n=== Safe batch: open GangSwap v2 (setGangSwapMigratorFor, effective at once) ===")
                : "\n=== Safe batch: list GangSwap v2 (createGangSwap stays as it is) ==="
        );
        if (open) {
            console.log("Open only once the GangSwap v2 integrations are ready (not checked here).");
        }
        console.log(_json(mainnet, owner, open, to, data));
    }

    // ---------------------------------------------------------------- checks
    function _migratorData(address pad, address quote) internal view returns (bytes memory) {
        return quote == GangLaunchpad3(payable(pad)).wbnb()
            ? abi.encodeCall(IGangSwapPad.gangSwapMigrator, ())
            : abi.encodeCall(IGangSwapPad.gangSwapMigratorFor, (quote));
    }

    function _setMigratorData(address pad, Version memory v) internal view returns (bytes memory) {
        return v.quote == GangLaunchpad3(payable(pad)).wbnb()
            ? abi.encodeCall(IGangSwapPad.setGangSwapMigrator, (v.migrator))
            : abi.encodeCall(IGangSwapPad.setGangSwapMigratorFor, (v.quote, v.migrator));
    }

    function _checkCurrent(address pad, address quote, address migrator, bool open, bool replace) internal view {
        (bool ok, bytes memory ret) = pad.staticcall(_migratorData(pad, quote));
        if (!ok || ret.length != 32) revert Check("pad does not serve GangSwap: upgrade it first");
        address current = abi.decode(ret, (address));
        if (current == address(0)) return;
        if (current == migrator) {
            // `list` stays possible: it repairs a live version that lost its fee operator
            if (open) revert Check("already open with this version");
            return;
        }
        if (!replace) revert Check("a version is already set: GANGSWAP_REPLACE=true to replace it");
        console.log("replaces, for new tokens, the current version", current);
        _checkOldFees(current);
    }

    /// @dev Every version selected by an existing token keeps its fee operator.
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

    /// @dev The version's contracts, read from the migrator; each one this build's code, wired to the others.
    function _version(address pad, address migrator, address router, address owner, address quote)
        internal
        returns (Version memory v)
    {
        GangLaunchpad3 p = GangLaunchpad3(payable(pad));
        if (migrator.code.length == 0 || router.code.length == 0) revert Check("GANGSWAP_MIGRATOR / GANGSWAP_ROUTER");
        IOpenMigrator m = IOpenMigrator(migrator);
        v.migrator = migrator;
        v.quote = quote;
        v.router = router;
        v.factory = m.factory();
        v.boost = m.boost();
        v.fees = IOpenFactory(v.factory).fees();
        v.bucket = IOpenFees(v.fees).bucket();
        if (v.bucket != address(p.platformBucket())) revert Check("fee bucket is not the pad's");
        if (Ownable(migrator).owner() != owner || Ownable(v.bucket).owner() != owner) {
            revert Check("the pad, the migrator and the fee bucket must have the same owner");
        }
        if (
            Ownable2Step(pad).pendingOwner() != address(0) || Ownable2Step(migrator).pendingOwner() != address(0)
                || _pending(v.bucket) != address(0)
        ) revert Check("an ownership transfer is pending");

        _sameCode(0, migrator, abi.encode(owner, v.factory, v.boost, quote));
        _sameCode(1, v.boost, abi.encode(migrator, quote, v.factory));
        _sameCode(2, v.fees, abi.encode(v.factory, migrator, v.bucket, quote, v.boost));
        _sameCode(3, v.factory, abi.encode(migrator, v.fees));
        _sameCode(4, router, abi.encode(v.factory, quote));
        IOpenV2Fees fees = IOpenV2Fees(v.fees);
        if (
            fees.boost() != v.boost || fees.migrator() != migrator || fees.factory() != v.factory
                || fees.quote() != quote
        ) {
            revert Check("fees wiring");
        }
        if (m.quote() != quote || !m.wired()) revert Check("migrator quote / wired");
        _checkRouterHash(router, v.factory);
        // The migrator must not list any other registered pad.
        address[] memory pads = GangPadRegistry(address(p.padRegistry())).pads();
        for (uint256 i; i < pads.length; i++) {
            if (pads[i] != pad && m.launchpads(pads[i])) revert Check("the migrator lists another pad");
        }
        // A factory whose migrator has not listed the pad must have no pairs.
        if (!m.launchpads(pad) && IOpenFactory(v.factory).allPairsLength() != 0) {
            revert Check("the factory has pairs already");
        }
    }

    /// @dev The router embeds the factory's pair init code hash as PUSH32 <hash>, exactly once.
    function _checkRouterHash(address router, address factory) internal view {
        bytes memory code = router.code;
        bytes memory needle = abi.encodePacked(hex"7f", IOpenV2Factory(factory).INIT_CODE_PAIR_HASH());
        uint256 count;
        for (uint256 i; i + needle.length <= code.length; i++) {
            uint256 j;
            while (j < needle.length && code[i + j] == needle[j]) j++;
            if (j == needle.length) count++;
        }
        if (count != 1) revert Check("router init code hash");
    }

    /// @dev `a` runs exactly what this build deploys with `args` (its immutables; state is checked by `wired()`).
    function _sameCode(uint256 i, address a, bytes memory args) internal {
        string memory artifact = _artifact(i);
        address ref = deployCode(string.concat("gangswap/out/", artifact, ".json"), args);
        if (a.codehash != ref.codehash) revert Check(string.concat("code is not this build's: ", artifact));
        _checkCreation(i, a, bytes.concat(vm.getCode(string.concat("gangswap/out/", artifact, ".json")), args));
    }

    /// @dev The named GANGSWAP_DEPLOY_TXS transaction must have created `a` with this build's creation code and arguments.
    function _checkCreation(uint256 i, address a, bytes memory initCode) internal virtual {
        string memory params = string.concat('["', vm.toString(_txs[i]), '"]');
        string memory receipt = vm.rpcJson("eth_getTransactionReceipt", params);
        if (vm.parseJsonAddress(receipt, ".contractAddress") != a) {
            revert Check(string.concat("GANGSWAP_DEPLOY_TXS: another contract: ", _artifact(i)));
        }
        string memory t = vm.rpcJson("eth_getTransactionByHash", params);
        if (keccak256(vm.parseJsonBytes(t, ".input")) != keccak256(initCode)) {
            revert Check(string.concat("creation code is not this build's: ", _artifact(i)));
        }
    }

    function _artifact(uint256 i) internal pure returns (string memory) {
        if (i == 0) return "GangSwapV2Migrator.sol/GangSwapV2Migrator";
        if (i == 1) return "GangSwapV2Boost.sol/GangSwapV2Boost";
        if (i == 2) return "GangSwapV2Fees.sol/GangSwapV2Fees";
        if (i == 3) return "GangSwapV2Pair.sol/GangSwapV2Factory";
        return "GangSwapV2Router.sol/GangSwapV2Router";
    }

    function _buildHash() internal view virtual returns (bytes32 h) {
        for (uint256 i; i < 5; i++) {
            h = keccak256(abi.encode(h, vm.getCode(string.concat("gangswap/out/", _artifact(i), ".json"))));
        }
    }

    function _pending(address a) internal view returns (address) {
        (bool ok, bytes memory ret) = a.staticcall(abi.encodeCall(Ownable2Step.pendingOwner, ()));
        return ok && ret.length == 32 ? abi.decode(ret, (address)) : address(0);
    }

    function _batch(address pad, Version memory v, bool open)
        internal
        view
        returns (address[] memory to, bytes[] memory data)
    {
        bool listed = IOpenMigrator(v.migrator).launchpads(pad);
        bool operator = SharedPlatformFeeBucket(v.bucket).operators(v.fees);
        if (open) {
            if (!listed || !operator) revert Check("the list step is not on chain yet");
            to = new address[](1);
            data = new bytes[](1);
            (to[0], data[0]) = (pad, _setMigratorData(pad, v));
            return (to, data);
        }
        if (listed && operator) revert Check("already listed: go on with GANGSWAP_STEP=open");
        uint256 n;
        to = new address[](2);
        data = new bytes[](2);
        if (!listed) (to[n], data[n++]) = (v.migrator, abi.encodeCall(IOpenMigrator.addLaunchpad, (pad)));
        if (!operator) {
            (to[n], data[n++]) = (v.bucket, abi.encodeCall(SharedPlatformFeeBucket.setOperator, (v.fees, true)));
        }
        assembly ("memory-safe") {
            mstore(to, n)
            mstore(data, n)
        }
    }

    /// @dev Each call as `prank` (the simulation) or, with 0, as the broadcaster.
    function _send(address[] memory to, bytes[] memory data, address prank) internal {
        for (uint256 i; i < to.length; i++) {
            if (prank != address(0)) vm.prank(prank);
            (bool ok,) = to[i].call(data[i]);
            if (!ok) revert Check("a batch call reverts");
        }
    }

    function _checkOpen(address pad, Version memory v) internal view {
        (bool ok, bytes memory ret) = pad.staticcall(_migratorData(pad, v.quote));
        if (!ok || ret.length != 32 || abi.decode(ret, (address)) != v.migrator) {
            revert Check("read back: gangSwapMigrator");
        }
        if (!IOpenMigrator(v.migrator).launchpads(pad)) revert Check("read back: launchpads");
        if (!SharedPlatformFeeBucket(v.bucket).operators(v.fees)) revert Check("read back: bucket operator");
    }

    // ---------------------------------------------------------------- the rehearsal (simulation only)
    function _rehearse(address pad, Version memory v, address owner) internal {
        GangLaunchpad3 p = GangLaunchpad3(payable(pad));
        address who = makeAddr("gangswap rehearsal");
        address registry = address(p.agentIdRegistry());
        vm.startPrank(owner);
        if (p.agentGateEnabled()) p.setAgentGate(false, registry);
        if (p.walletCapEnabled()) p.setWalletCapEnabled(false);
        vm.stopPrank();

        address t = _create(pad, v, who);
        if (p.kindOf(t) != Pad3GangSwapStore.KIND || IGangSwapPad(pad).gangSwapMigratorOf(t) != v.migrator) {
            revert Check("rehearsal: create");
        }
        (address rp, uint8 kind) = GangPadRegistry(address(p.padRegistry())).lookup(t);
        if (rp != pad || kind != Pad3GangSwapStore.KIND) revert Check("rehearsal: the registry does not know kind 4");

        _rehearseTrade(p, v, t, who);
    }

    function _rehearseTrade(GangLaunchpad3 p, Version memory v, address t, address who) internal {
        bool wrapped = v.quote == p.wbnb();
        uint256 target = wrapped ? G : Pad3Module(payable(address(p))).graduationAmountFor(v.quote, address(0), G);
        if (wrapped) vm.deal(who, 20 ether);
        else deal(v.quote, who, 3 * target);
        vm.startPrank(who, who);
        if (wrapped) IOpenWbnb(v.quote).deposit{value: 14 ether}();
        IERC20(v.quote).approve(address(p), 2 * target);
        p.buy(t, 2 * target, 0);
        vm.stopPrank();
        (uint8 st,, address pair,,) = p.getTokenInfo(t);
        if (st != 4 || pair == address(0) || IOpenFactory(v.factory).getPair(t, v.quote) != pair) {
            revert Check("rehearsal: graduation");
        }
        _rehearseFees(v, pair, t, target / 6, who);
    }

    function _rehearseFees(Version memory v, address pair, address t, uint256 tradeAmount, address who) internal {
        IOpenBoost boost = IOpenBoost(v.boost);
        (address bp,,, uint128 total, uint128 left) = boost.boosts(t);
        if (bp != pair || total == 0 || left != total) revert Check("rehearsal: boost");
        boost.step(t);

        _swap(v.router, v.quote, t, tradeAmount, who);
        _swap(v.router, t, v.quote, IERC20(t).balanceOf(who), who);
        _collectPlatform(v, pair, t, v.quote, false);

        (, uint64 lastStepAt,,, uint128 remaining) = boost.boosts(t);
        if (remaining == 0) revert Check("rehearsal: boost");
        while (remaining != 0) {
            vm.warp(uint256(lastStepAt) + 8);
            boost.step(t);
            (, lastStepAt,,, remaining) = boost.boosts(t);
        }
        vm.warp(uint256(lastStepAt) + IOpenV2Fees(v.fees).GRACE() + 1);
        _collectPlatform(v, pair, t, v.quote, true);

        _swap(v.router, v.quote, t, tradeAmount, who);
        _swap(v.router, t, v.quote, IERC20(t).balanceOf(who), who);
        _claim(v, pair, t, v.quote, who);
    }

    function _collectPlatform(Version memory v, address pair, address token, address quote, bool closing) internal {
        IOpenV2Fees fees = IOpenV2Fees(v.fees);
        SharedPlatformFeeBucket bucket = SharedPlatformFeeBucket(v.bucket);
        uint256 accrued = bucket.accruedQuote(quote);
        uint256 parked = fees.pendingPlatform();
        uint256 got = fees.collect(pair);
        if (
            (!closing && got == 0) || parked + got == 0 || bucket.accruedQuote(quote) - accrued != parked + got
                || fees.pendingPlatform() != 0 || fees.creatorFeeOf(token) != 0 || fees.windowClosed(token) != closing
        ) revert Check(closing ? "rehearsal: closing fees" : "rehearsal: window fees");
    }

    function _claim(Version memory v, address pair, address token, address quote, address who) internal {
        IOpenV2Fees fees = IOpenV2Fees(v.fees);
        SharedPlatformFeeBucket bucket = SharedPlatformFeeBucket(v.bucket);
        uint256 accrued = bucket.accruedQuote(quote);
        uint256 had = IERC20(quote).balanceOf(who);
        uint256 amount = IOpenV2Pair(pair).feeAccrued();
        uint256 creatorShare = amount * 7000 / 10_000;
        vm.prank(who);
        uint256 paid = fees.claim(token, who);
        if (
            creatorShare == 0 || paid != creatorShare || IERC20(quote).balanceOf(who) - had != creatorShare
                || bucket.accruedQuote(quote) - accrued != amount - creatorShare || fees.pendingPlatform() != 0
                || fees.creatorFeeOf(token) != 0 || IOpenV2Pair(pair).feeAccrued() != 0
        ) revert Check("rehearsal: creator claim");
    }

    function _create(address pad, Version memory v, address who) internal returns (address t) {
        Pad3Module m = Pad3Module(payable(pad));
        bytes memory data = v.quote == GangLaunchpad3(payable(pad)).wbnb()
            ? abi.encodeCall(IGangSwapPad.createGangSwap, ("Rehearsal", "GSR", "", "", G, v.migrator))
            : abi.encodeCall(
                IGangSwapPad.createGangSwapQuoted, ("Rehearsal", "GSR", "", "", v.quote, address(0), G, v.migrator)
            );
        address f = m.vanityDeployer();
        if (f == address(0)) {
            vm.prank(who, who);
            (bool ok, bytes memory result) = pad.call(data);
            if (!ok) {
                assembly ("memory-safe") { revert(add(result, 32), mload(result)) }
            }
            return abi.decode(result, (address));
        }
        bytes32 hash = Pad3VanityDeployer(f).tokenInitCodeHash("Rehearsal", "GSR", "", address(0), 0, 0, false);
        (bytes32 salt,) = Pad3VanitySalt.find(f, who, hash);
        vm.prank(who, who);
        t = m.createWithSalt(salt, data);
    }

    /// @dev A swap on the router at exactly its quote.
    function _swap(address router, address a, address b, uint256 amount, address who) internal {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (a, b);
        uint256 out = IOpenRouter(router).getAmountsOut(amount, path)[1];
        uint256 had = IERC20(b).balanceOf(who);
        vm.startPrank(who, who);
        IERC20(a).approve(router, amount);
        IOpenRouter(router).swapExactTokensForTokens(amount, out, path, who, vm.getBlockTimestamp());
        vm.stopPrank();
        if (out == 0 || IERC20(b).balanceOf(who) - had != out) revert Check("rehearsal: router");
    }

    // ---------------------------------------------------------------- output
    function _json(bool mainnet, address safe, bool open, address[] memory to, bytes[] memory data)
        internal
        pure
        returns (string memory j)
    {
        j = string.concat(
            '{"version":"1.0","chainId":"',
            mainnet ? "56" : "97",
            '","createdAt":0,"meta":{"name":"gang: ',
            open
                ? (bytes4(data[0]) == IGangSwapPad.setGangSwapMigratorFor.selector
                        ? "open GangSwap v2 (setGangSwapMigratorFor)"
                        : "open GangSwap v2 (setGangSwapMigrator)")
                : "list GangSwap v2 (addLaunchpad, fee operator)",
            '","txBuilderVersion":"1.16.5","createdFromSafeAddress":"',
            vm.toString(safe),
            '"},"transactions":['
        );
        for (uint256 i; i < to.length; i++) {
            j = string.concat(
                j,
                i == 0 ? "" : ",",
                '{"to":"',
                vm.toString(to[i]),
                '","value":"0","data":"',
                vm.toString(data[i]),
                '","contractMethod":null,"contractInputsValues":null}'
            );
        }
        j = string.concat(j, "]}");
    }

    function _eq(string memory a, string memory b) internal pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }

    function _broadcasting() internal view returns (bool) {
        return vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.isContext(VmSafe.ForgeContext.ScriptResume);
    }
}
