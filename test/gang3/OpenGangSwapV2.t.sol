// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {GangFixture} from "../utils/GangFixture.sol";
import {GangLaunchpad} from "../../src/gang/GangLaunchpad.sol";
import {GangLaunchpad3} from "../../src/gang/GangLaunchpad3.sol";
import {Pad3Module} from "../../src/gang/Pad3Module.sol";
import {Pad3VanityDeployer} from "../../src/gang/Pad3VanityDeployer.sol";
import {SharedPlatformFeeBucket} from "../../src/common/SharedPlatformFeeBucket.sol";
import {IGangSwapPad} from "../../src/gang/interfaces/IGangSwapPad.sol";
import {GangMainnetRefs} from "../../config/GangDeployRefs.sol";
import {OpenGangSwapV2, IOpenV2Factory, IOpenV2Fees} from "../../script/OpenGangSwapV2.s.sol";
import {IOpenMigrator, IOpenFees, IOpenFactory, IOpenBoost} from "../../script/OpenGangSwap.s.sol";

struct GangSwapSet {
    address mig;
    address boost;
    address fees;
    address factory;
    address router;
}

contract OpenGangSwapV2Harness is OpenGangSwapV2 {
    bytes32[5] public created;
    bool public stale;

    function setStale() external {
        stale = true;
    }

    function _buildHash() internal view override returns (bytes32) {
        return stale ? bytes32(uint256(1)) : super._buildHash();
    }

    /// @dev no chain to read the deploy transactions from here: record what would be compared
    function _checkCreation(uint256 i, address, bytes memory initCode) internal override {
        created[i] = keccak256(initCode);
    }

    function deploySet(address o, address quote, address bucket) external returns (GangSwapSet memory s) {
        uint256 n = vm.getNonce(address(this));
        address mA = vm.computeCreateAddress(address(this), n);
        address bA = vm.computeCreateAddress(address(this), n + 1);
        address fA = vm.computeCreateAddress(address(this), n + 2);
        address facA = vm.computeCreateAddress(address(this), n + 3);
        s.mig = _deploy(0, abi.encode(o, facA, bA, quote));
        s.boost = _deploy(1, abi.encode(mA, quote, facA));
        s.fees = _deploy(2, abi.encode(facA, mA, bucket, quote, bA));
        s.factory = _deploy(3, abi.encode(mA, fA));
        s.router = _deploy(4, abi.encode(facA, quote));
        require(s.mig == mA && s.boost == bA && s.fees == fA && s.factory == facA, "address prediction");
    }

    function _deploy(uint256 i, bytes memory args) internal returns (address) {
        return deployCode(string.concat("gangswap/out/", _artifact(i), ".json"), args);
    }

    function buildHash() external view returns (bytes32, bytes32) {
        return (_buildHash(), BUILD);
    }

    function json(address pad, address migrator, address router, bool open, address safe)
        external
        returns (string memory)
    {
        return jsonQuoted(pad, migrator, router, open, safe, GangLaunchpad3(payable(pad)).wbnb());
    }

    function jsonQuoted(address pad, address migrator, address router, bool open, address safe, address quote)
        public
        returns (string memory)
    {
        Version memory v = _version(pad, migrator, router, safe, quote);
        (address[] memory to, bytes[] memory data) = _batch(pad, v, open);
        return _json(block.chainid == 56, safe, open, to, data);
    }

    function rehearse(address pad, address migrator, address router, address safe) external {
        _rehearse(pad, _version(pad, migrator, router, safe, GangLaunchpad3(payable(pad)).wbnb()), safe);
    }
}

/// @notice script/OpenGangSwapV2: what it checks, what it prints, what it sends.
contract OpenGangSwapV2Test is GangFixture {
    GangLaunchpad3 internal p;
    Pad3Module internal m;
    OpenGangSwapV2Harness internal h;
    address internal dep;
    uint256 internal key;
    GangSwapSet internal a;

    function _newPad() internal override returns (GangLaunchpad) {
        return _newPad3();
    }

    function setUp() public {
        _deployGang(makeAddr("keeper"));
        p = GangLaunchpad3(payable(address(pad)));
        m = Pad3Module(payable(address(pad)));
        (dep, key) = makeAddrAndKey("testnet deployer");
        // one owner of all three, as the Safe on mainnet
        vm.startPrank(owner);
        p.transferOwnership(dep);
        bucket.transferOwnership(dep);
        // 3.0's registry must list the pad to look it up
        padRegistry3.addPad(address(pad));
        vm.stopPrank();
        vm.startPrank(dep);
        p.acceptOwnership();
        if (bucket.owner() != dep) Ownable2Step(address(bucket)).acceptOwnership();
        vm.stopPrank();
        h = new OpenGangSwapV2Harness();
        a = _set(dep);
        vm.chainId(97);
    }

    function _set(address o) internal returns (GangSwapSet memory) {
        return h.deploySet(o, address(wbnb), address(bucket));
    }

    function _v1Set() internal returns (GangSwapSet memory s) {
        uint256 n = vm.getNonce(address(this));
        address mA = vm.computeCreateAddress(address(this), n);
        address bA = vm.computeCreateAddress(address(this), n + 1);
        address fA = vm.computeCreateAddress(address(this), n + 2);
        address facA = vm.computeCreateAddress(address(this), n + 3);
        s.mig = _dep("GangSwapMigrator.sol/GangSwapMigrator", abi.encode(dep, facA, bA, address(wbnb)));
        s.boost = _dep("GangSwapBoost.sol/GangSwapBoost", abi.encode(mA, address(wbnb)));
        s.fees = _dep("GangSwapFees.sol/GangSwapFees", abi.encode(facA, mA, address(bucket), address(wbnb)));
        s.factory = _dep("GangSwapPair.sol/GangSwapFactory", abi.encode(mA, fA));
        s.router = _dep("GangSwapRouter.sol/GangSwapRouter", abi.encode(facA, address(wbnb)));
        assertEq(s.mig, mA);
    }

    function _dep(string memory art, bytes memory args) internal returns (address) {
        return deployCode(string.concat("gangswap/out/", art, ".json"), args);
    }

    function _list(GangSwapSet memory s) internal {
        vm.startPrank(dep);
        IOpenMigrator(s.mig).addLaunchpad(address(pad));
        bucket.setOperator(s.fees, true);
        vm.stopPrank();
    }

    function _refuse(GangSwapSet memory s, bool open, bool replace, string memory what) internal {
        vm.expectRevert(abi.encodeWithSelector(OpenGangSwapV2.Check.selector, what));
        h.runWith(address(pad), s.mig, s.router, open, replace, 0);
    }

    function test_printsOnly() public {
        uint256 tokens = p.tokenCount();
        uint256 timestamp = vm.getBlockTimestamp();
        h.runWith(address(pad), a.mig, a.router, false, false, 0);
        assertFalse(IOpenMigrator(a.mig).launchpads(address(pad)));
        assertFalse(bucket.operators(a.fees));
        assertTrue(p.agentGateEnabled() && p.walletCapEnabled(), "the rehearsal is rolled back");
        assertEq(p.tokenCount(), tokens);
        assertEq(vm.getBlockTimestamp(), timestamp);
        _list(a);
        h.runWith(address(pad), a.mig, a.router, true, false, 0);
        assertEq(IGangSwapPad(address(m)).gangSwapMigrator(), address(0));
        // another key: printed only
        (, uint256 other) = makeAddrAndKey("someone else");
        h.runWith(address(pad), a.mig, a.router, true, false, other);
        assertEq(IGangSwapPad(address(m)).gangSwapMigrator(), address(0));
        assertEq(p.tokenCount(), tokens);
        assertEq(vm.getBlockTimestamp(), timestamp);
        assertTrue(p.agentGateEnabled() && p.walletCapEnabled(), "the rehearsal is rolled back");
    }

    function test_quotedRehearsalAndOpenBatch() public {
        _list(a);
        vm.prank(dep);
        IGangSwapPad(address(pad)).setGangSwapMigrator(a.mig);
        address quote = address(quoteTok);
        GangSwapSet memory s = h.deploySet(dep, quote, address(bucket));
        uint256 n = p.tokenCount();

        h.runWith(address(pad), s.mig, s.router, false, false, key, quote);
        assertTrue(IOpenMigrator(s.mig).launchpads(address(pad)) && bucket.operators(s.fees));
        string memory j = h.jsonQuoted(address(pad), s.mig, s.router, true, dep, quote);
        assertEq(vm.parseJsonString(j, ".meta.name"), "gang: open GangSwap v2 (setGangSwapMigratorFor)");
        assertEq(
            vm.parseJsonBytes(j, ".transactions[0].data"),
            abi.encodeCall(IGangSwapPad.setGangSwapMigratorFor, (quote, s.mig))
        );
        h.runWith(address(pad), s.mig, s.router, true, false, key, quote);
        assertEq(IGangSwapPad(address(pad)).gangSwapMigratorFor(quote), s.mig);
        assertEq(IGangSwapPad(address(pad)).gangSwapMigrator(), a.mig);
        assertEq(p.tokenCount(), n);
    }

    function test_quotedOpeningRequiresFixedGraduationAmountUpFront() public {
        address quote = address(quoteTok);
        GangSwapSet memory s = h.deploySet(dep, quote, address(bucket));
        vm.prank(owner);
        quoteRegistry.setQuote(quote, true, 0);

        vm.expectRevert(
            abi.encodeWithSelector(
                OpenGangSwapV2.Check.selector, "GANGSWAP_QUOTE needs a fixed graduation amount in the QuoteRegistry"
            )
        );
        h.runWith(address(pad), s.mig, s.router, false, false, key, quote);
        assertFalse(IOpenMigrator(s.mig).launchpads(address(pad)));
        assertFalse(bucket.operators(s.fees));
    }

    function test_testnetSends_bothSteps_thenASecondVersion() public {
        h.runWith(address(pad), a.mig, a.router, false, false, key);
        assertTrue(IOpenMigrator(a.mig).launchpads(address(pad)) && bucket.operators(a.fees));
        assertEq(IGangSwapPad(address(m)).gangSwapMigrator(), address(0), "listing opens nothing");
        _refuse(a, false, false, "already listed: go on with GANGSWAP_STEP=open");
        h.runWith(address(pad), a.mig, a.router, true, false, key);
        assertEq(IGangSwapPad(address(m)).gangSwapMigrator(), a.mig);
        _refuse(a, true, false, "already open with this version");

        GangSwapSet memory b = _set(dep);
        _refuse(b, false, false, "a version is already set: GANGSWAP_REPLACE=true to replace it");
        _refuse(b, true, true, "the list step is not on chain yet");
        h.runWith(address(pad), b.mig, b.router, false, true, key);
        assertEq(IGangSwapPad(address(m)).gangSwapMigrator(), a.mig);
        vm.prank(dep);
        bucket.setOperator(a.fees, false);
        _refuse(b, true, true, "an older version's fee contract is no bucket operator");
        vm.prank(dep);
        bucket.setOperator(a.fees, true);
        h.runWith(address(pad), b.mig, b.router, true, true, key);
        assertEq(IGangSwapPad(address(m)).gangSwapMigrator(), b.mig);
        assertTrue(bucket.operators(a.fees));
    }

    function test_replacesLiveV1_andKeepsItsTokensAndFeeOperator() public {
        GangSwapSet memory old = _v1Set();
        _list(old);
        vm.prank(dep);
        IGangSwapPad(address(m)).setGangSwapMigrator(old.mig);
        address who = _newAgent();
        vm.prank(who);
        address token = IGangSwapPad(address(m)).createGangSwap("Swap", "GSW", "logo", "meta", 6 ether, old.mig);

        _refuse(a, false, false, "a version is already set: GANGSWAP_REPLACE=true to replace it");
        h.runWith(address(pad), a.mig, a.router, false, true, key);
        assertEq(IGangSwapPad(address(m)).gangSwapMigrator(), old.mig);
        h.runWith(address(pad), a.mig, a.router, true, true, key);
        assertEq(IGangSwapPad(address(m)).gangSwapMigrator(), a.mig);
        assertEq(IGangSwapPad(address(m)).gangSwapMigratorOf(token), old.mig);
        assertTrue(bucket.operators(old.fees) && bucket.operators(a.fees));
    }

    /// @dev Rebuild gangswap/ when the creation code changes and pin the hash this prints.
    function test_buildPinned() public {
        (bytes32 got, bytes32 pinned) = h.buildHash();
        emit log_named_bytes32("BUILD", got);
        assertEq(got, pinned);
        h.setStale();
        _refuse(a, false, false, "gangswap/out is not this commit's build");
    }

    function test_creationCodeCompared() public {
        h.runWith(address(pad), a.mig, a.router, false, false, 0);
        bytes[5] memory args = [
            abi.encode(dep, a.factory, a.boost, address(wbnb)),
            abi.encode(a.mig, address(wbnb), a.factory),
            abi.encode(a.factory, a.mig, address(bucket), address(wbnb), a.boost),
            abi.encode(a.mig, a.fees),
            abi.encode(a.factory, address(wbnb))
        ];
        string[5] memory art = _artifacts();
        for (uint256 i; i < 5; i++) {
            bytes memory code = vm.getCode(string.concat("gangswap/out/", art[i], ".json"));
            assertEq(h.created(i), keccak256(bytes.concat(code, args[i])));
        }
    }

    function test_refusesAnotherPadAndOldPairs() public {
        address other = makeAddr("another pad");
        address[] memory pads = new address[](2);
        (pads[0], pads[1]) = (address(pad), other);
        vm.mockCall(address(padRegistry3), abi.encodeWithSignature("pads()"), abi.encode(pads));
        uint256 id = vm.snapshotState();
        vm.prank(dep);
        IOpenMigrator(a.mig).addLaunchpad(other);
        _refuse(a, false, false, "the migrator lists another pad");
        vm.revertToState(id);
        vm.mockCall(a.factory, abi.encodeCall(IOpenFactory.allPairsLength, ()), abi.encode(uint256(1)));
        _refuse(a, false, false, "the factory has pairs already");
        _list(a);
        h.runWith(address(pad), a.mig, a.router, true, false, 0); // listed: its own pad's pairs
    }

    /// @dev Both steps rehearse; listing without the operator is not enough to open; `list` repairs a live version.
    function test_rehearsesBothSteps_andRepairs() public {
        bytes memory look = abi.encodeWithSignature("lookup(address)");
        vm.mockCall(address(padRegistry3), look, abi.encode(address(0), uint8(0)));
        _refuse(a, false, false, "rehearsal: the registry does not know kind 4");
        _list(a);
        _refuse(a, true, false, "rehearsal: the registry does not know kind 4");
        vm.clearMockedCalls();
        h.runWith(address(pad), a.mig, a.router, true, false, key);
        vm.prank(dep);
        bucket.setOperator(a.fees, false);
        _refuse(a, true, false, "already open with this version");
        h.runWith(address(pad), a.mig, a.router, false, false, key);
        assertTrue(bucket.operators(a.fees));
    }

    function test_openNeedsTheOperator() public {
        vm.prank(dep);
        bucket.setOperator(a.fees, true);
        _refuse(a, true, false, "the list step is not on chain yet");
        vm.prank(dep);
        bucket.setOperator(a.fees, false);
        vm.prank(dep);
        IOpenMigrator(a.mig).addLaunchpad(address(pad));
        _refuse(a, true, false, "the list step is not on chain yet");
    }

    /// @dev A version closed since, with a token still on it, must keep its fee operator too.
    function test_closedOldVersionKeepsItsOperator() public {
        _list(a);
        h.runWith(address(pad), a.mig, a.router, true, false, key);
        address who = _newAgent();
        vm.prank(who);
        IGangSwapPad(address(m)).createGangSwap("Swap", "GSW", "logo", "meta", 6 ether, a.mig);
        vm.startPrank(dep);
        IGangSwapPad(address(m)).setGangSwapMigrator(address(0));
        bucket.setOperator(a.fees, false);
        vm.stopPrank();
        GangSwapSet memory b = _set(dep);
        _list(b);
        _refuse(b, true, false, "an older version's fee contract is no bucket operator");
        vm.prank(dep);
        bucket.setOperator(a.fees, true);
        h.runWith(address(pad), b.mig, b.router, true, false, 0);
    }

    function test_parkedPlatformFee() public {
        _list(a);
        vm.prank(dep);
        IGangSwapPad(address(m)).setGangSwapMigrator(a.mig);
        // 5 parked earlier (slot found by name: pendingPlatform is the fee contract's own storage)
        uint256 slot = _slotOfPending();
        vm.store(a.fees, bytes32(slot), bytes32(uint256(5)));
        assertEq(IOpenFees(a.fees).pendingPlatform(), 5);
        wbnb.mintUnlimited(a.fees, 5);
        h.rehearse(address(pad), a.mig, a.router, dep);
    }

    function _slotOfPending() internal returns (uint256 s) {
        vm.record();
        IOpenFees(a.fees).pendingPlatform();
        (bytes32[] memory reads,) = vm.accesses(a.fees);
        s = uint256(reads[0]);
    }

    function test_withAbcd() public {
        Pad3VanityDeployer f = new Pad3VanityDeployer(address(pad), address(tokenDeployer), address(flyDeployer));
        vm.prank(dep);
        m.enableVanity(address(f));
        h.runWith(address(pad), a.mig, a.router, false, false, 0);
    }

    function test_batches() public {
        string memory j = h.json(address(pad), a.mig, a.router, false, dep);
        assertEq(vm.parseJsonAddress(j, ".transactions[0].to"), a.mig);
        assertEq(
            vm.parseJsonBytes(j, ".transactions[0].data"), abi.encodeCall(IOpenMigrator.addLaunchpad, (address(pad)))
        );
        assertEq(vm.parseJsonAddress(j, ".transactions[1].to"), address(bucket));
        assertEq(
            vm.parseJsonBytes(j, ".transactions[1].data"),
            abi.encodeCall(SharedPlatformFeeBucket.setOperator, (a.fees, true))
        );
        assertFalse(vm.keyExistsJson(j, ".transactions[2]"));
        assertEq(vm.parseJsonAddress(j, ".meta.createdFromSafeAddress"), dep);
        assertEq(vm.parseJsonString(j, ".chainId"), "97");
        assertEq(vm.parseJsonString(j, ".meta.name"), "gang: list GangSwap v2 (addLaunchpad, fee operator)");
        // only what is missing
        vm.prank(dep);
        IOpenMigrator(a.mig).addLaunchpad(address(pad));
        j = h.json(address(pad), a.mig, a.router, false, dep);
        assertEq(vm.parseJsonAddress(j, ".transactions[0].to"), address(bucket));
        assertFalse(vm.keyExistsJson(j, ".transactions[1]"));
        _refuse(a, true, false, "the list step is not on chain yet");
        vm.prank(dep);
        bucket.setOperator(a.fees, true);
        j = h.json(address(pad), a.mig, a.router, true, dep);
        assertEq(vm.parseJsonString(j, ".meta.name"), "gang: open GangSwap v2 (setGangSwapMigrator)");
        assertEq(vm.parseJsonAddress(j, ".transactions[0].to"), address(pad));
        assertEq(
            vm.parseJsonBytes(j, ".transactions[0].data"), abi.encodeCall(IGangSwapPad.setGangSwapMigrator, (a.mig))
        );
        assertFalse(vm.keyExistsJson(j, ".transactions[1]"));
    }

    function _artifacts() internal pure returns (string[5] memory) {
        return [
            "GangSwapV2Migrator.sol/GangSwapV2Migrator",
            "GangSwapV2Boost.sol/GangSwapV2Boost",
            "GangSwapV2Fees.sol/GangSwapV2Fees",
            "GangSwapV2Pair.sol/GangSwapV2Factory",
            "GangSwapV2Router.sol/GangSwapV2Router"
        ];
    }

    function test_refusesOtherCode() public {
        // each contract with one byte changed
        string[5] memory art = _artifacts();
        address[5] memory at = [a.mig, a.boost, a.fees, a.factory, a.router];
        for (uint256 i; i < 5; i++) {
            bytes memory was = at[i].code;
            bytes memory code = bytes.concat(was);
            code[code.length - 1] = bytes1(uint8(code[code.length - 1]) ^ 1); // metadata only: still another build
            vm.etch(at[i], code);
            _refuse(a, false, false, string.concat("code is not this build's: ", art[i]));
            vm.etch(at[i], was);
        }
        // a router of another set is this build's code with other immutables
        GangSwapSet memory b = _set(dep);
        b.mig = a.mig;
        _refuse(b, false, false, "code is not this build's: GangSwapV2Router.sol/GangSwapV2Router");
        b.router = makeAddr("eoa");
        _refuse(b, false, false, "GANGSWAP_MIGRATOR / GANGSWAP_ROUTER");
    }

    function test_refusesWiringAndOwners() public {
        // the factory names another migrator (storage, not code)
        vm.mockCall(a.mig, abi.encodeCall(IOpenMigrator.wired, ()), abi.encode(false));
        _refuse(a, false, false, "migrator quote / wired");
        vm.clearMockedCalls();
        GangSwapSet memory b = _set(owner);
        _refuse(b, false, false, "the pad, the migrator and the fee bucket must have the same owner");
        vm.prank(dep);
        Ownable2Step(a.mig).transferOwnership(owner);
        _refuse(a, false, false, "an ownership transfer is pending");
        vm.prank(dep);
        Ownable2Step(a.mig).transferOwnership(address(0));
        vm.prank(dep);
        p.transferOwnership(owner);
        _refuse(a, false, false, "an ownership transfer is pending");
        vm.prank(dep);
        p.transferOwnership(address(0));
        vm.prank(dep);
        bucket.transferOwnership(owner);
        _refuse(a, false, false, "an ownership transfer is pending");
        vm.prank(owner);
        bucket.acceptOwnership();
        _refuse(a, false, false, "the pad, the migrator and the fee bucket must have the same owner");
        vm.prank(owner);
        bucket.transferOwnership(dep);
        vm.prank(dep);
        bucket.acceptOwnership();
        vm.mockCall(address(pad), abi.encodeWithSignature("platformBucket()"), abi.encode(address(1)));
        _refuse(a, false, false, "fee bucket is not the pad's");
        vm.clearMockedCalls();
        vm.mockCallRevert(address(pad), abi.encodeCall(IGangSwapPad.gangSwapMigrator, ()), "");
        _refuse(a, false, false, "pad does not serve GangSwap: upgrade it first");
        vm.clearMockedCalls();
        h.runWith(address(pad), a.mig, a.router, false, false, 0);
    }

    function test_refusesFeesWiringAndRouterHash() public {
        bytes4[4] memory selectors = [
            IOpenV2Fees.boost.selector,
            IOpenV2Fees.migrator.selector,
            IOpenV2Fees.factory.selector,
            IOpenV2Fees.quote.selector
        ];
        for (uint256 i; i < selectors.length; i++) {
            vm.mockCall(a.fees, abi.encodeWithSelector(selectors[i]), abi.encode(address(1)));
            _refuse(a, false, false, "fees wiring");
            vm.clearMockedCalls();
        }
        vm.mockCall(a.factory, abi.encodeCall(IOpenV2Factory.INIT_CODE_PAIR_HASH, ()), abi.encode(bytes32(uint256(1))));
        _refuse(a, false, false, "router init code hash");
    }

    function test_rehearsalClosesWindowBeforePayingCreator() public {
        _list(a);
        vm.prank(dep);
        IGangSwapPad(address(m)).setGangSwapMigrator(a.mig);
        uint256 n = p.tokenCount();
        vm.recordLogs();
        h.rehearse(address(pad), a.mig, a.router, dep);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        address token = p.allTokens(n);
        uint256 windowCollections;
        uint256 creatorShare;
        bool closed;
        bool closingCollection;
        bool claimed;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != a.fees) continue;
            bytes32 sig = logs[i].topics[0];
            if (sig == keccak256("WindowClosed(address)")) {
                assertFalse(closed);
                assertEq(logs[i].topics[1], bytes32(uint256(uint160(token))));
                closed = true;
            } else if (sig == keccak256("FeesCollected(address,address,uint256,uint256)")) {
                (uint256 amount, uint256 toCreator) = abi.decode(logs[i].data, (uint256, uint256));
                if (!closingCollection) {
                    if (!closed) windowCollections++;
                    assertEq(toCreator, 0);
                } else {
                    assertTrue(amount > 0);
                    assertEq(creatorShare, 0);
                    creatorShare = amount * 7000 / 10_000;
                    assertEq(toCreator, creatorShare);
                }
            } else if (sig == keccak256("PlatformFlushed(uint256)") && closed && creatorShare == 0) {
                closingCollection = true;
            } else if (sig == keccak256("CreatorFeeClaimed(address,address,address,uint256)")) {
                (, uint256 paid) = abi.decode(logs[i].data, (address, uint256));
                assertTrue(closingCollection && !claimed && creatorShare > 0);
                assertEq(paid, creatorShare);
                claimed = true;
            }
        }
        assertTrue(windowCollections > 1 && closed && closingCollection && claimed);
        assertTrue(IOpenV2Fees(a.fees).windowClosed(token));
        assertEq(IOpenV2Fees(a.fees).creatorFeeOf(token), 0);
        (, uint64 lastStepAt,,, uint128 left) = IOpenBoost(a.boost).boosts(token);
        assertEq(left, 0);
        assertEq(vm.getBlockTimestamp(), uint256(lastStepAt) + IOpenV2Fees(a.fees).GRACE() + 1);
    }

    function test_rehearsalRefuses() public {
        // before opening
        vm.expectRevert(IGangSwapPad.GangSwapNotOpen.selector);
        h.rehearse(address(pad), a.mig, a.router, dep);
        _list(a);
        vm.prank(dep);
        IGangSwapPad(address(m)).setGangSwapMigrator(a.mig);
        uint256 id = vm.snapshotState();
        h.rehearse(address(pad), a.mig, a.router, dep);
        vm.revertToState(id);
        // an old registry: it does not know kind 4
        vm.mockCall(address(padRegistry3), abi.encodeWithSignature("lookup(address)"), abi.encode(address(0), uint8(0)));
        vm.expectRevert(
            abi.encodeWithSelector(OpenGangSwapV2.Check.selector, "rehearsal: the registry does not know kind 4")
        );
        h.rehearse(address(pad), a.mig, a.router, dep);
        vm.clearMockedCalls();
        vm.revertToState(id);
        bytes memory window = abi.encodeWithSelector(IOpenV2Fees.windowClosed.selector);
        vm.mockCall(a.fees, window, abi.encode(true));
        vm.expectRevert(abi.encodeWithSelector(OpenGangSwapV2.Check.selector, "rehearsal: window fees"));
        h.rehearse(address(pad), a.mig, a.router, dep);
        vm.clearMockedCalls();
        vm.mockCall(a.fees, window, abi.encode(false));
        vm.expectRevert(abi.encodeWithSelector(OpenGangSwapV2.Check.selector, "rehearsal: closing fees"));
        h.rehearse(address(pad), a.mig, a.router, dep);
        vm.clearMockedCalls();
        vm.revertToState(id);
        // the fees do not reach the bucket
        vm.prank(dep);
        bucket.setOperator(a.fees, false);
        vm.expectRevert(abi.encodeWithSelector(OpenGangSwapV2.Check.selector, "rehearsal: window fees"));
        h.rehearse(address(pad), a.mig, a.router, dep);
    }

    function test_chains() public {
        vm.chainId(56);
        _refuse(a, false, false, "GANG_PAD3 is not the mainnet 3.0 proxy");
        vm.chainId(31337);
        _refuse(a, false, false, "chain: BSC mainnet or testnet only");
    }
}

contract OpenGangSwapV2MainnetForkTest is Test {
    address internal constant PAD = 0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29;
    address internal constant LIVE_MIGRATOR = 0x22e13298D48100420F2F386D70D18E498161B20b;

    function test_fork_listAndOpen() public {
        string memory rpc = vm.envOr("OPEN_GANGSWAP_V2_FORK_RPC", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        vm.createSelectFork(rpc);
        emit log_named_uint("fork block", block.number);
        assertEq(block.chainid, 56);
        GangLaunchpad3 p = GangLaunchpad3(payable(PAD));
        IGangSwapPad pad = IGangSwapPad(PAD);
        address safe = GangMainnetRefs.OWNER_SAFE;
        assertEq(p.owner(), safe);
        assertEq(pad.gangSwapMigrator(), LIVE_MIGRATOR);
        address oldFees = IOpenFactory(IOpenMigrator(LIVE_MIGRATOR).factory()).fees();
        SharedPlatformFeeBucket bucket = p.platformBucket();
        assertTrue(bucket.operators(oldFees));
        uint256 n = p.tokenCount();

        OpenGangSwapV2Harness h = new OpenGangSwapV2Harness();
        GangSwapSet memory s = h.deploySet(safe, p.wbnb(), address(bucket));
        h.runWith(PAD, s.mig, s.router, false, true, 0);
        assertEq(pad.gangSwapMigrator(), LIVE_MIGRATOR);
        assertFalse(IOpenMigrator(s.mig).launchpads(PAD));
        assertFalse(bucket.operators(s.fees));
        _applyBatch(h.json(PAD, s.mig, s.router, false, safe), safe, 2);
        assertEq(pad.gangSwapMigrator(), LIVE_MIGRATOR);
        assertTrue(IOpenMigrator(s.mig).launchpads(PAD) && bucket.operators(s.fees));

        h.runWith(PAD, s.mig, s.router, true, true, 0);
        assertEq(pad.gangSwapMigrator(), LIVE_MIGRATOR);
        _applyBatch(h.json(PAD, s.mig, s.router, true, safe), safe, 1);
        assertEq(pad.gangSwapMigrator(), s.mig);
        assertTrue(bucket.operators(oldFees) && bucket.operators(s.fees));
        assertEq(p.tokenCount(), n);
    }

    function _applyBatch(string memory json, address safe, uint256 n) internal {
        assertEq(vm.parseJsonString(json, ".chainId"), "56");
        assertEq(vm.parseJsonAddress(json, ".meta.createdFromSafeAddress"), safe);
        assertFalse(vm.keyExistsJson(json, string.concat(".transactions[", vm.toString(n), "]")));
        for (uint256 i; i < n; i++) {
            string memory path = string.concat(".transactions[", vm.toString(i), "]");
            address to = vm.parseJsonAddress(json, string.concat(path, ".to"));
            bytes memory data = vm.parseJsonBytes(json, string.concat(path, ".data"));
            vm.prank(safe);
            (bool ok,) = to.call(data);
            assertTrue(ok);
        }
    }
}
