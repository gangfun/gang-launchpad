// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {GangFixture} from "../utils/GangFixture.sol";
import {GangLaunchpad} from "../../src/gang/GangLaunchpad.sol";
import {GangLaunchpad3} from "../../src/gang/GangLaunchpad3.sol";
import {Pad3Module} from "../../src/gang/Pad3Module.sol";
import {Pad3VanityDeployer} from "../../src/gang/Pad3VanityDeployer.sol";
import {IGangSwapPad} from "../../src/gang/interfaces/IGangSwapPad.sol";
import {OpenGangSwapV3} from "../../script/OpenGangSwapV3.s.sol";
import {IOpenMigrator} from "../../script/OpenGangSwap.s.sol";
import {GangSwapSet} from "./OpenGangSwapV2.t.sol";

contract OpenGangSwapV3Test is GangFixture {
    GangLaunchpad3 internal p;
    IGangSwapPad internal gs;
    OpenGangSwapV3 internal script;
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
    }

    function setUp() public {
        vm.chainId(97);
        _deployGang(makeAddr("keeper"));
        p = GangLaunchpad3(payable(address(pad)));
        gs = IGangSwapPad(address(pad));
        script = new OpenGangSwapV3();
        v3Set = _deployV3Set(owner, address(wbnb), address(bucket));
    }

    function test_listAndOpenScriptRehearsalSucceeds() public {
        // Step 1: list dry-run & full rehearsal rolls back state cleanly
        script.runWith(address(pad), v3Set.mig, v3Set.router, false, false, 0);
        assertFalse(IOpenMigrator(v3Set.mig).launchpads(address(pad)));
        assertFalse(bucket.operators(v3Set.fees));
        assertEq(gs.gangSwapDefaultMigrator(), address(0));

        // Execute list step as owner
        vm.startPrank(owner);
        IOpenMigrator(v3Set.mig).addLaunchpad(address(pad));
        bucket.setOperator(v3Set.fees, true);
        vm.stopPrank();

        // Step 2: open dry-run & full rehearsal
        script.runWith(address(pad), v3Set.mig, v3Set.router, true, false, 0);
        assertEq(gs.gangSwapDefaultMigrator(), address(0));

        // Execute open step as owner
        vm.prank(owner);
        gs.setGangSwapDefaultMigrator(v3Set.mig);
        assertEq(gs.gangSwapDefaultMigrator(), v3Set.mig);
    }

    function test_listAndOpenScriptRehearsalWithVanityEnabled() public {
        Pad3VanityDeployer vanity = new Pad3VanityDeployer(address(pad), address(tokenDeployer), address(flyDeployer));
        vm.prank(owner);
        Pad3Module(payable(address(pad))).enableVanity(address(vanity));

        // Both list and open rehearsals succeed when abcd vanity mode is enabled (mainnet parity)
        script.runWith(address(pad), v3Set.mig, v3Set.router, false, false, 0);
        vm.startPrank(owner);
        IOpenMigrator(v3Set.mig).addLaunchpad(address(pad));
        bucket.setOperator(v3Set.fees, true);
        vm.stopPrank();
        script.runWith(address(pad), v3Set.mig, v3Set.router, true, false, 0);
    }
}
