// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {GangModulePadScript} from "./GangModulePadScript.sol";
import {IGangPad} from "../src/gang/interfaces/IGangPad.sol";
import {GangPreGateVault} from "../src/gang/GangPreGateVault.sol";

/// @title DeployGangPreGateVault — deploys standalone GangPreGateVault over GangLaunchpad 3.0 (0 pad upgrades needed)
/// @dev Env: GANG_PAD3 (mainnet) / GANG_PAD* (testnet), PREGATE_VAULT (optional existing), PREGATE_KEEPER (optional
///      priority keeper; 0 = permissionless), DEPLOYER_PRIVATE_KEY, GANG_MAINNET_OK=true for mainnet broadcast.
contract DeployGangPreGateVault is GangModulePadScript {
    error WrongChain(uint256 chainId);
    error MainnetNotAllowed();
    error WiringCheck(string what);

    function run() external returns (GangPreGateVault vault) {
        bool mainnet = block.chainid == 56;
        if (!mainnet && block.chainid != 97) revert WrongChain(block.chainid);
        bool broadcasting =
            vm.isContext(VmSafe.ForgeContext.ScriptBroadcast) || vm.isContext(VmSafe.ForgeContext.ScriptResume);
        if (mainnet && broadcasting && !vm.envOr("GANG_MAINNET_OK", false)) revert MainnetNotAllowed();

        address pad = _modulePad(mainnet);
        if (mainnet && pad != MAINNET_PAD_3) revert WiringCheck("pad: GangLaunchpad 3.0 only");

        vault = GangPreGateVault(payable(vm.envOr("PREGATE_VAULT", address(0))));
        if (address(vault) == address(0)) {
            address keeper = vm.envOr("PREGATE_KEEPER", address(0));
            vm.startBroadcast(vm.envUint("DEPLOYER_PRIVATE_KEY"));
            vault = new GangPreGateVault(pad, keeper);
            vm.stopBroadcast();
        }

        check(pad, address(vault));
        checkCode(address(vault));
        console.log("pad              ", pad);
        console.log("GangPreGateVault ", address(vault));
        console.log("  wbnb           ", vault.wbnb());
        console.log("  keeper         ", vault.keeper());
        console.log("block            ", block.number);
    }

    function check(address pad, address vault) public view {
        if (vault.code.length == 0) revert WiringCheck("vault.code");
        GangPreGateVault v = GangPreGateVault(payable(vault));
        if (v.pad() != pad) revert WiringCheck("vault.pad");
        if (v.wbnb() != IGangPad(pad).wbnb()) revert WiringCheck("vault.wbnb");
    }

    /// @notice Revert unless `vault` has the exact runtime bytecode of a fresh deployment from this repo over the same
    ///         pad and keeper.
    function checkCode(address vault) public {
        GangPreGateVault live = GangPreGateVault(payable(vault));
        address ref = address(new GangPreGateVault(live.pad(), live.keeper()));
        if (keccak256(ref.code) != keccak256(vault.code)) revert WiringCheck("vault.runtimeCode");
    }
}
