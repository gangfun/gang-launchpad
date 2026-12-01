// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {GangLaunchpad3} from "../src/gang/GangLaunchpad3.sol";
import {Pad3Module} from "../src/gang/Pad3Module.sol";
import {Pad3VanityDeployer} from "../src/gang/Pad3VanityDeployer.sol";
import {GangPreGateVault} from "../src/gang/GangPreGateVault.sol";
import {IGangLaunchpad} from "../src/gang/interfaces/IGangLaunchpad.sol";
import {IGangAgentWindow} from "../src/gang/interfaces/IGangAgentWindow.sol";
import {Pad3VanitySalt} from "./Pad3VanitySalt.sol";

/// @dev Non-agent human wallet stand-in owned by the deployer for testnet acceptance.
contract PreGateTestDepositor {
    address public immutable owner;

    constructor() {
        owner = msg.sender;
    }

    receive() external payable {}

    function depositBnb(GangPreGateVault vault, address token) external payable {
        require(msg.sender == owner, "owner");
        vault.depositBnb{value: msg.value}(token);
    }

    function cancel(GangPreGateVault vault, address token) external {
        require(msg.sender == owner, "owner");
        vault.cancel(token);
    }

    function exitOnCurve(GangPreGateVault vault, address token, uint256 shares) external returns (uint256) {
        require(msg.sender == owner, "owner");
        return vault.exitOnCurve(token, shares, 0);
    }

    function sweepBnb(address payable to) external {
        require(msg.sender == owner, "owner");
        (bool ok,) = to.call{value: address(this).balance}("");
        require(ok, "sweep");
    }
}

/// @title PreGateTestnetAcceptance — end-to-end BSC testnet (chain 97) acceptance of GangPreGateVault
/// @notice Two-phase acceptance run:
///         PHASE=1: deployer creates a 2-minute Agent-window WBNB curve token, deploys a non-Agent depositor,
///                  queues 0.05 BNB, tests cancel before the 30s lock window, re-queues 0.05 BNB, and logs TOKEN /
///                  DEPOSITOR / OPEN_AT.
///         PHASE=2 (run at or after OPEN_AT): executes `vault.execute(TOKEN, 1)` (by keeper if inside 30s priority
///                  window, else permissionless), asserts `state == EXECUTED`, exits 100% on curve via `exitOnCurve`,
///                  and sweeps returned BNB back to deployer.
/// @dev TESTNET ONLY (chainId == 97).
///      Env: DEPLOYER_PRIVATE_KEY, PREGATE_VAULT, PHASE (1 or 2); PHASE=2 also requires TOKEN and DEPOSITOR.
contract PreGateTestnetAcceptance is Script {
    string internal constant NAME = "Glasshouse Test";
    string internal constant SYMBOL = "GHT";
    uint16 internal constant WINDOW_MINUTES = 2;
    uint256 internal constant QUEUE_BNB = 0.05 ether;

    error Check(string what);

    function run() external {
        require(block.chainid == 97, "testnet only");
        uint256 phase = vm.envUint("PHASE");
        if (phase == 1) _phase1();
        else if (phase == 2) _phase2();
        else revert Check("PHASE must be 1 or 2");
    }

    function _phase1() internal {
        uint256 pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address dev = vm.addr(pk);
        GangPreGateVault vault = GangPreGateVault(payable(vm.envAddress("PREGATE_VAULT")));
        GangLaunchpad3 pad = GangLaunchpad3(payable(vault.pad()));
        if (!pad.isAgent(dev)) revert Check("deployer must hold an Agent ID");

        address vanity = Pad3Module(payable(address(pad))).vanityDeployer();
        if (vanity == address(0)) revert Check("vanityDeployer not enabled");

        bytes32 initHash = Pad3VanityDeployer(vanity).tokenInitCodeHash(NAME, SYMBOL, "", address(0), 0, 0, false);
        (bytes32 salt, address expectedTok) = Pad3VanitySalt.find(vanity, dev, initHash);
        IGangLaunchpad.TaxConfig memory none;
        bytes memory inner = abi.encodeCall(
            GangLaunchpad3.createWithGradTarget, (NAME, SYMBOL, "", "", pad.wbnb(), address(0), none, 6 ether)
        );
        bytes memory data = abi.encodeCall(Pad3Module.createWithSalt, (salt, inner));

        uint256 queueBnb = vm.envOr("QUEUE_BNB", QUEUE_BNB);
        vm.startBroadcast(pk);
        address tok = IGangAgentWindow(address(pad)).createWithAgentWindow(WINDOW_MINUTES, data);
        PreGateTestDepositor dep = new PreGateTestDepositor();
        // Queue -> test free cancel before 30s lock -> sweep back -> re-queue for Phase 2 execution
        dep.depositBnb{value: queueBnb}(vault, tok);
        dep.cancel(vault, tok);
        dep.sweepBnb(payable(dev));
        dep.depositBnb{value: queueBnb}(vault, tok);
        vm.stopBroadcast();

        if (tok != expectedTok) revert Check("token address mismatch");
        (GangPreGateVault.State st,,, uint32 cnt, uint256 totalDep,,,,) = vault.pools(tok);
        if (st != GangPreGateVault.State.QUEUING || cnt != 1 || totalDep != queueBnb) revert Check("pool state");

        uint40 openAt = IGangAgentWindow(address(pad)).agentOpenAt(tok);
        console.log("TOKEN     ", tok);
        console.log("DEPOSITOR ", address(dep));
        console.log("OPEN_AT   ", openAt);
        console.log("KEEPER    ", vault.keeper());
        console.log("ok: phase 1 (2m Agent-window token created, cancel tested, 0.05 BNB queued)");
    }

    function _phase2() internal {
        uint256 pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address dev = vm.addr(pk);
        GangPreGateVault vault = GangPreGateVault(payable(vm.envAddress("PREGATE_VAULT")));
        address tok = vm.envAddress("TOKEN");
        PreGateTestDepositor dep = PreGateTestDepositor(payable(vm.envAddress("DEPOSITOR")));

        if (!vault.canExecute(tok)) revert Check("canExecute is false: wait until OPEN_AT");

        vm.startBroadcast(pk);
        vault.execute(tok, 1);
        (uint256 deposited, uint256 shares,,,,,) = vault.previewUser(tok, address(dep));
        if (deposited != QUEUE_BNB || shares != QUEUE_BNB) revert Check("user position");
        uint256 bnbOut = dep.exitOnCurve(vault, tok, shares);
        dep.sweepBnb(payable(dev));
        vm.stopBroadcast();

        (GangPreGateVault.State st,,,,,,,, uint256 tRem) = vault.pools(tok);
        if (st != GangPreGateVault.State.EXECUTED) revert Check("state != EXECUTED");
        if (tRem != 0 || bnbOut == 0) revert Check("exitOnCurve failed");

        console.log("BNB_OUT   ", bnbOut);
        console.log("ok: phase 2 (atomic open buy executed, pre-graduation curve exit succeeded, BNB swept)");
    }

    function report() external view {
        GangPreGateVault vault = GangPreGateVault(payable(vm.envAddress("PREGATE_VAULT")));
        address tok = vm.envAddress("TOKEN");
        (
            GangPreGateVault.State st,
            address quote,
            uint40 openAt,
            uint32 cnt,
            uint256 totalDep,
            uint256 spent,
            uint256 overflow,
            uint256 shRem,
            uint256 tRem
        ) = vault.pools(tok);
        console.log("state           ", uint8(st));
        console.log("quote / openAt  ", quote, openAt);
        console.log("depositors      ", cnt);
        console.log("totalDeposited  ", totalDep);
        console.log("spent / overflow", spent, overflow);
        console.log("shares / tokens ", shRem, tRem);
        console.log("canExecute      ", vault.canExecute(tok));
        console.log("needsRefundFlip ", vault.needsRefundFlip(tok));
    }
}
