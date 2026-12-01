// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {GangModulePadScript} from "./GangModulePadScript.sol";
import {IGangPad} from "../src/gang/interfaces/IGangPad.sol";
import {GangHandlerAdmin} from "../src/gang/GangHandlerAdmin.sol";
import {GangClaimRegistry} from "../src/gang/GangClaimRegistry.sol";
import {GangClaimModule} from "../src/gang/GangClaimModule.sol";
import {GangClaimModuleFactory} from "../src/gang/GangClaimModuleFactory.sol";

interface IClaimHandlerOwner {
    function owner() external view returns (address);
}

interface IClaimVanityCheck {
    function vanityDeployer() external view returns (address);
}

/// @title DeployGangClaimModuleFactory — deploys GangClaimRegistry + GangClaimModuleFactory on a live GangHandlerAdmin
/// @notice Prints the single Safe batch call `admin.setFactory(factory, true)` on mainnet; on testnet sends it when
///         the deployer owns the admin.
/// @dev Env: GANG_PAD3 (mainnet) / GANG_PAD* (testnet), HANDLER_ADMIN, CLAIM_REGISTRY (optional), CLAIM_FACTORY
///      (optional), CLAIM_ATTESTER, CLAIM_GUARDIAN, CLAIM_CHALLENGE_WINDOW (default 6h), GANG_QUOTE,
///      DEPLOYER_PRIVATE_KEY, GANG_MAINNET_OK=true for mainnet broadcast.
contract DeployGangClaimModuleFactory is GangModulePadScript {
    address internal constant MAINNET_SAFE = 0x2866369F7acEFC9760bdE7779362fae5cD68B41E;
    address internal constant MAINNET_ADMIN_3 = 0xC833CEC2B283759003945C0Bf8C048aB1949Af76;
    address internal constant MAINNET_GANG = 0x0c6302401aa5325C2E36F170f52C00B1d220B405;

    error WrongChain(uint256 chainId);
    error MainnetNotAllowed();
    error WiringCheck(string what);

    function run() external returns (GangClaimRegistry registry, GangClaimModuleFactory factory) {
        bool mainnet = block.chainid == 56;
        if (!mainnet && block.chainid != 97) revert WrongChain(block.chainid);
        bool broadcasting =
            vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.isContext(VmSafe.ForgeContext.ScriptResume);
        if (mainnet && broadcasting && !vm.envOr("GANG_MAINNET_OK", false)) revert MainnetNotAllowed();

        address pad = _modulePad(mainnet);
        if (mainnet && pad != MAINNET_PAD_3) revert WiringCheck("pad: GangLaunchpad 3.0 only");
        if (mainnet && !vanityEnabled(pad)) revert WiringCheck("pad: abcd deployer not enabled");

        address admin = vm.envAddress("HANDLER_ADMIN");
        address gangQuote = vm.envOr("GANG_QUOTE", mainnet ? MAINNET_GANG : address(0));
        registry = GangClaimRegistry(vm.envOr("CLAIM_REGISTRY", address(0)));
        factory = GangClaimModuleFactory(vm.envOr("CLAIM_FACTORY", address(0)));

        if (address(registry) == address(0) || address(factory) == address(0)) {
            uint256 pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
            address regOwner = mainnet ? MAINNET_SAFE : vm.addr(pk);
            vm.startBroadcast(pk);
            if (address(registry) == address(0)) {
                address attester = vm.envAddress("CLAIM_ATTESTER");
                address guardian = vm.envAddress("CLAIM_GUARDIAN");
                uint64 win = uint64(vm.envOr("CLAIM_CHALLENGE_WINDOW", uint256(6 hours)));
                registry = new GangClaimRegistry(regOwner, attester, guardian, win);
            }
            if (address(factory) == address(0)) {
                factory = new GangClaimModuleFactory(pad, admin, address(registry), gangQuote);
            }
            vm.stopBroadcast();
        }

        check(pad, admin, address(registry), address(factory));
        if (GangClaimModule(factory.implementation()).gangQuote() != gangQuote) revert WiringCheck("gangQuote");
        checkCode(address(factory));
        bytes[] memory batch = pendingBatch(admin, address(factory));
        _print(pad, admin, address(registry), address(factory), batch);

        if (!mainnet && batch.length != 0) {
            uint256 pk = vm.envOr("DEPLOYER_PRIVATE_KEY", uint256(0));
            if (pk != 0 && vm.addr(pk) == GangHandlerAdmin(admin).owner()) {
                vm.startBroadcast(pk);
                GangHandlerAdmin(admin).setFactory(address(factory), true);
                vm.stopBroadcast();
                if (pendingBatch(admin, address(factory)).length != 0) revert WiringCheck("batch");
                console.log("testnet: setFactory sent by the deployer");
            }
        }
    }

    function vanityEnabled(address pad) public view returns (bool) {
        try IClaimVanityCheck(pad).vanityDeployer() returns (address d) {
            return d != address(0);
        } catch {
            return false;
        }
    }

    function check(address pad, address admin, address registry, address factory) public view {
        address handler = IGangPad(pad).taxHandler();
        if (admin.code.length == 0) revert WiringCheck("admin.code");
        if (GangHandlerAdmin(admin).handler() != handler) revert WiringCheck("admin.handler");
        if (registry.code.length == 0) revert WiringCheck("registry.code");
        if (factory.code.length == 0) revert WiringCheck("factory.code");
        GangClaimModuleFactory f = GangClaimModuleFactory(factory);
        if (f.pad() != pad) revert WiringCheck("factory.pad");
        if (f.admin() != admin) revert WiringCheck("factory.admin");
        if (f.registry() != registry) revert WiringCheck("factory.registry");
        GangClaimModule impl = GangClaimModule(f.implementation());
        if (impl.pad() != pad) revert WiringCheck("implementation.pad");
        if (impl.taxHandler() != handler) revert WiringCheck("implementation.taxHandler");
        if (impl.registry() != registry) revert WiringCheck("implementation.registry");
        if (impl.factory() != factory) revert WiringCheck("implementation.factory");
        if (impl.moduleType() != bytes32("claim-burn-v1")) revert WiringCheck("implementation.moduleType");
        if (IClaimHandlerOwner(handler).owner() != admin) revert WiringCheck("admin.handlerOwner");
        if (block.chainid == 56 && pad != MAINNET_PAD_3) revert WiringCheck("pad: GangLaunchpad 3.0 only");
        if (block.chainid == 56 && !vanityEnabled(pad)) revert WiringCheck("pad: abcd deployer not enabled");
        if (block.chainid == 56 && admin != MAINNET_ADMIN_3) revert WiringCheck("admin: 3.0's GangHandlerAdmin");
        if (block.chainid == 56 && GangHandlerAdmin(admin).owner() != MAINNET_SAFE) revert WiringCheck("admin.owner");
        if (block.chainid == 56 && GangClaimRegistry(registry).owner() != MAINNET_SAFE) {
            revert WiringCheck("registry.owner");
        }
        if (block.chainid == 56 && impl.gangQuote() != MAINNET_GANG) revert WiringCheck("implementation.gangQuote");
    }

    /// @notice Revert unless `factory` and its implementation have the exact runtime bytecode of a fresh deployment
    ///         from this repo over the same pad, admin, registry and gangQuote (swapping only the differing immutables).
    function checkCode(address factory) public {
        GangClaimModuleFactory live = GangClaimModuleFactory(factory);
        address liveImpl = live.implementation();
        GangClaimModuleFactory ref = new GangClaimModuleFactory(
            live.pad(), live.admin(), live.registry(), GangClaimModule(liveImpl).gangQuote()
        );
        address refImpl = ref.implementation();
        bytes memory code = _swap(address(ref).code, refImpl, liveImpl);
        if (keccak256(code) != keccak256(factory.code)) revert WiringCheck("factory.runtimeCode");
        code = _swap(_swap(refImpl.code, address(ref), factory), refImpl, liveImpl);
        if (keccak256(code) != keccak256(liveImpl.code)) revert WiringCheck("implementation.runtimeCode");
    }

    function _swap(bytes memory code, address from, address to) internal pure returns (bytes memory) {
        bytes20 f = bytes20(from);
        bytes20 t = bytes20(to);
        for (uint256 i; i + 20 <= code.length; i++) {
            bytes20 w;
            assembly ("memory-safe") {
                w := mload(add(add(code, 32), i))
            }
            if (w != f) continue;
            for (uint256 j; j < 20; j++) {
                code[i + j] = t[j];
            }
            i += 19;
        }
        return code;
    }

    function pendingBatch(address admin, address factory) public view returns (bytes[] memory calls) {
        if (GangHandlerAdmin(admin).isFactory(factory)) return new bytes[](0);
        calls = new bytes[](1);
        calls[0] = abi.encodePacked(admin, abi.encodeCall(GangHandlerAdmin.setFactory, (factory, true)));
    }

    function _print(address pad, address admin, address registry, address factory, bytes[] memory batch) internal view {
        console.log("pad                    ", pad);
        console.log("GangHandlerAdmin       ", admin);
        console.log("GangClaimRegistry      ", registry);
        console.log("  owner                ", GangClaimRegistry(registry).owner());
        console.log("  attester             ", GangClaimRegistry(registry).attester());
        console.log("  guardian             ", GangClaimRegistry(registry).guardian());
        console.log("  challengeWindow      ", GangClaimRegistry(registry).challengeWindow());
        console.log("GangClaimModuleFactory ", factory);
        console.log("  implementation       ", GangClaimModuleFactory(factory).implementation());
        console.log("block                  ", block.number);
        if (batch.length == 0) {
            console.log("Safe batch: nothing to do (factory allowed)");
            return;
        }
        console.log("Safe batch (the admin's owner):");
        console.log("  to  ", admin);
        console.logBytes(abi.encodeCall(GangHandlerAdmin.setFactory, (factory, true)));
    }
}
