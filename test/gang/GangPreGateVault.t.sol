// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {GangFixture} from "../utils/GangFixture.sol";
import {GangLaunchpad} from "../../src/gang/GangLaunchpad.sol";
import {GangPreGateVault} from "../../src/gang/GangPreGateVault.sol";
import {IGangAgentWindow} from "../../src/gang/interfaces/IGangAgentWindow.sol";
import {IGangLaunchpad} from "../../src/gang/interfaces/IGangLaunchpad.sol";
import {DeployGangPreGateVault} from "../../script/DeployGangPreGateVault.s.sol";

/// @dev Contract that rejects native BNB transfers (verifies WBNB fallback on refund/exit).
contract RejectBnbDepositor {
    GangPreGateVault public immutable vault;

    constructor(GangPreGateVault v) {
        vault = v;
    }

    function deposit(address token) external payable {
        vault.depositBnb{value: msg.value}(token);
    }

    function cancel(address token) external {
        vault.cancel(token);
    }
}

contract GangPreGateVaultTest is GangFixture {
    address keeper = makeAddr("keeper");
    address agentDev;
    address humanA = makeAddr("human_no_agent_a");
    address humanB = makeAddr("human_no_agent_b");
    GangPreGateVault vault;

    string constant CREATE_SIG = "create(string,string,string,string,address,address,(uint16,uint16,uint16,address))";

    function _newPad() internal override returns (GangLaunchpad) {
        return _newPad3();
    }

    function setUp() public {
        _deployGang(keeper);
        agentDev = _newAgent();
        vault = new GangPreGateVault(address(pad), keeper);
    }

    function _createWindowToken(uint16 windowMinutes, address quote) internal returns (address tok, uint40 openAt) {
        IGangLaunchpad.TaxConfig memory tax =
            IGangLaunchpad.TaxConfig({buyTaxBps: 0, sellTaxBps: 0, dividendBps: 0, recipient: address(0)});
        bytes memory data = abi.encodeWithSignature(CREATE_SIG, "Glass", "GLS", "logo", "meta", quote, address(0), tax);
        vm.prank(agentDev);
        tok = IGangAgentWindow(address(pad)).createWithAgentWindow(windowMinutes, data);
        openAt = IGangAgentWindow(address(pad)).agentOpenAt(tok);
    }

    function test_deploy_script_check_and_queue_guards() public {
        DeployGangPreGateVault script = new DeployGangPreGateVault();
        script.check(address(pad), address(vault));
        script.checkCode(address(vault));
        assertEq(vault.keeper(), keeper);

        // Token without agent window rejected
        address plain = _createV3(agentDev, address(wbnb), _tax(0, 0, 0, address(0)));
        vm.deal(humanA, 1 ether);
        vm.prank(humanA);
        vm.expectRevert(GangPreGateVault.NoAgentWindow.selector);
        vault.depositBnb{value: 0.1 ether}(plain);

        // Dust deposit rejected for WBNB
        (address tok,) = _createWindowToken(10, address(wbnb));
        vm.prank(humanA);
        vm.expectRevert(GangPreGateVault.DepositTooSmall.selector);
        vault.depositBnb{value: 0.005 ether}(tok);

        // Stray native BNB rejected
        vm.prank(humanA);
        (bool ok,) = address(vault).call{value: 0.1 ether}("");
        assertFalse(ok);
    }

    function test_queue_lock_window_cancel_and_pre_grad_curve_exit() public {
        (address tok, uint40 openAt) = _createWindowToken(10, address(wbnb));
        assertFalse(pad.isAgent(humanA));
        assertFalse(pad.isAgent(humanB));

        vm.deal(humanA, 10 ether);
        vm.deal(humanB, 10 ether);

        // Humans queue during window (no Agent ID required!)
        vm.prank(humanA);
        vault.depositBnb{value: 2 ether}(tok);
        vm.prank(humanB);
        vault.depositBnb{value: 1 ether}(tok);

        // Cancel allowed before last 30s lock window
        vm.warp(openAt - 31 seconds);
        uint256 bBefore = humanB.balance;
        vm.prank(humanB);
        vault.cancel(tok);
        assertEq(humanB.balance - bBefore, 1 ether);

        // Re-deposit allowed even inside final 30s, but cancel is locked!
        vm.warp(openAt - 20 seconds);
        vm.prank(humanB);
        vault.depositBnb{value: 2 ether}(tok);
        vm.prank(humanB);
        vm.expectRevert(GangPreGateVault.CancelLocked.selector);
        vault.cancel(tok);

        // Cannot execute before openAt
        vm.prank(keeper);
        vm.expectRevert(GangPreGateVault.WindowNotOpen.selector);
        vault.execute(tok, 0);

        // At openAt: atomic batch buy executes! Both humans share exact same average price!
        vm.warp(openAt);
        assertTrue(vault.canExecute(tok));
        vm.prank(keeper);
        vault.execute(tok, 1);

        (
            GangPreGateVault.State st,,,,
            uint256 totalDep,
            uint256 totalSpent,
            uint256 overflow,
            uint256 shRem,
            uint256 tRem
        ) = vault.pools(tok);
        assertEq(uint8(st), uint8(GangPreGateVault.State.EXECUTED));
        assertEq(totalDep, 4 ether);
        assertEq(totalSpent, 4 ether);
        assertEq(overflow, 0);
        assertEq(shRem, 4 ether);
        assertGt(tRem, 0);
        assertFalse(_graduated(tok));

        // Still on curve -> claimTokens reverts NotGraduated, but humanA can exitOnCurve back to BNB!
        vm.prank(humanA);
        vm.expectRevert(GangPreGateVault.NotGraduated.selector);
        vault.claimTokens(tok);

        uint256 aBalBefore = humanA.balance;
        vm.prank(humanA);
        uint256 bnbOut = vault.exitOnCurve(tok, 2 ether, 1);
        assertGt(bnbOut, 1.9 ether); // ~2% round-trip curve fee
        assertEq(humanA.balance - aBalBefore, bnbOut);

        // Token later graduates -> humanB claims remaining 100% of their spot tokens!
        _graduate(tok);
        vm.prank(humanB);
        (uint256 tokOut, uint256 ovOut) = vault.claimTokens(tok);
        assertGt(tokOut, 0);
        assertEq(ovOut, 0);
        assertEq(IERC20(tok).balanceOf(humanB), tokOut);
    }

    function test_oversubscribed_instant_graduation_and_pro_rata_overflow_refund() public {
        (address tok, uint40 openAt) = _createWindowToken(10, address(wbnb));
        vm.deal(humanA, 20 ether);
        vm.deal(humanB, 20 ether);

        // Queue 24 BNB total (curve graduates at ~15 BNB -> ~9 BNB oversubscription!)
        vm.prank(humanA);
        vault.depositBnb{value: 16 ether}(tok); // 2/3 share
        vm.prank(humanB);
        vault.depositBnb{value: 8 ether}(tok); // 1/3 share

        vm.warp(openAt);
        vm.prank(keeper);
        vault.execute(tok, 1);
        assertTrue(_graduated(tok), "batch buy should graduate token instantly");

        (,,,,,, uint256 overflow,,) = vault.pools(tok);
        assertGt(overflow, 5 ether, "should have significant oversubscription refund");

        // Both claim spot tokens + exact 2:1 overflow BNB refund!
        uint256 aBnb0 = humanA.balance;
        uint256 bBnb0 = humanB.balance;

        vm.prank(humanA);
        (uint256 tokA, uint256 ovA) = vault.claimTokens(tok);
        vm.prank(humanB);
        (uint256 tokB, uint256 ovB) = vault.claimTokens(tok);

        assertEq(IERC20(tok).balanceOf(humanA), tokA);
        assertEq(IERC20(tok).balanceOf(humanB), tokB);
        assertApproxEqAbs(tokA, tokB * 2, 2);
        assertApproxEqAbs(ovA, ovB * 2, 2);
        assertEq(humanA.balance - aBnb0, ovA);
        assertEq(humanB.balance - bBnb0, ovB);
    }

    function test_graduated_before_open_switches_to_refund_only_and_never_buys_amm() public {
        (address tok, uint40 openAt) = _createWindowToken(10, address(wbnb));
        vm.deal(humanA, 5 ether);
        vm.prank(humanA);
        vault.depositBnb{value: 3 ether}(tok);

        // Agents graduate the token INSIDE the agent window before openAt!
        _graduate(tok);
        assertTrue(_graduated(tok));

        // Even inside final 30s, humanA can cancel immediately because graduatedEarly == true
        vm.warp(openAt - 5 seconds);
        uint256 before = humanA.balance;
        vm.prank(humanA);
        vault.cancel(tok);
        assertEq(humanA.balance - before, 3 ether);
        (GangPreGateVault.State st,,,,,,,,) = vault.pools(tok);
        assertEq(uint8(st), uint8(GangPreGateVault.State.REFUND_ONLY));
    }

    function test_exec_grace_expiry_allows_full_refund_and_multi_token_isolation() public {
        (address tok1, uint40 open1) = _createWindowToken(10, address(wbnb));
        (address tok2, uint40 open2) = _createWindowToken(10, address(wbnb));

        vm.deal(humanA, 20 ether);
        vm.deal(humanB, 20 ether);

        vm.prank(humanA);
        vault.depositBnb{value: 5 ether}(tok1);
        vm.prank(humanB);
        vault.depositBnb{value: 10 ether}(tok2);

        // Execute tok1 at open1 (5 BNB spent) -> tok2's 10 BNB must remain 100% intact!
        vm.warp(open1);
        vm.prank(keeper);
        vault.execute(tok1, 1);

        // Never execute tok2 -> past EXEC_GRACE (5 min): canExecute is false, needsRefundFlip is true, anyone flips!
        vm.warp(open2 + 5 minutes);
        assertFalse(vault.canExecute(tok2));
        assertTrue(vault.needsRefundFlip(tok2));
        vm.prank(humanA);
        vault.execute(tok2, 0);
        (GangPreGateVault.State st2,,,,,,,,) = vault.pools(tok2);
        assertEq(uint8(st2), uint8(GangPreGateVault.State.REFUND_ONLY));
        assertFalse(vault.needsRefundFlip(tok2));

        uint256 bBefore = humanB.balance;
        vm.prank(humanB);
        vault.cancel(tok2);
        assertEq(humanB.balance - bBefore, 10 ether);
    }

    function test_keeper_priority_window_and_permissionless_fallback() public {
        (address tok, uint40 openAt) = _createWindowToken(10, address(wbnb));
        vm.deal(humanA, 5 ether);
        vm.prank(humanA);
        vault.depositBnb{value: 2 ether}(tok);

        // At openAt: third-party cannot front-run with minTokensOut=0 during KEEPER_PRIORITY (30s)
        vm.warp(openAt);
        assertTrue(vault.canExecute(tok));
        assertFalse(vault.needsRefundFlip(tok));
        vm.prank(humanB);
        vm.expectRevert(GangPreGateVault.KeeperWindow.selector);
        vault.execute(tok, 0);

        // Still blocked at openAt + 29s
        vm.warp(openAt + 29 seconds);
        vm.prank(humanB);
        vm.expectRevert(GangPreGateVault.KeeperWindow.selector);
        vault.execute(tok, 0);

        // At openAt + 30s: permissionless fallback opens so users are never stuck if keeper is down
        vm.warp(openAt + 30 seconds);
        vm.prank(humanB);
        vault.execute(tok, 1);
        (GangPreGateVault.State st,,,,,,,,) = vault.pools(tok);
        assertEq(uint8(st), uint8(GangPreGateVault.State.EXECUTED));
    }

    function test_early_graduation_view_flags_and_permissionless_refund_flip() public {
        (address tok, uint40 openAt) = _createWindowToken(10, address(wbnb));
        vm.deal(humanA, 5 ether);
        vm.prank(humanA);
        vault.depositBnb{value: 2 ether}(tok);

        _graduate(tok);
        vm.warp(openAt);

        // Graduated before open -> canExecute is false, needsRefundFlip is true, and non-keeper can flip immediately!
        assertFalse(vault.canExecute(tok));
        assertTrue(vault.needsRefundFlip(tok));
        vm.prank(humanB);
        vault.execute(tok, 0);
        (GangPreGateVault.State st,,,,,,,,) = vault.pools(tok);
        assertEq(uint8(st), uint8(GangPreGateVault.State.REFUND_ONLY));
    }

    function test_reject_bnb_contract_receives_wbnb_fallback() public {
        (address tok, uint40 openAt) = _createWindowToken(10, address(wbnb));
        RejectBnbDepositor bad = new RejectBnbDepositor(vault);
        vm.deal(address(this), 2 ether);
        bad.deposit{value: 1 ether}(tok);

        vm.warp(openAt - 1 minutes);
        bad.cancel(tok);
        assertEq(wbnb.balanceOf(address(bad)), 1 ether);
    }

    function testFuzz_pro_rata_conservation(uint96 depA, uint96 depB) public {
        depA = uint96(bound(depA, 0.05 ether, 12 ether));
        depB = uint96(bound(depB, 0.05 ether, 12 ether));

        (address tok, uint40 openAt) = _createWindowToken(10, address(wbnb));
        vm.deal(humanA, depA);
        vm.deal(humanB, depB);

        vm.prank(humanA);
        vault.depositBnb{value: depA}(tok);
        vm.prank(humanB);
        vault.depositBnb{value: depB}(tok);

        vm.warp(openAt);
        vm.prank(keeper);
        vault.execute(tok, 1);

        if (!_graduated(tok)) _graduate(tok);

        vm.prank(humanA);
        (uint256 tokA, uint256 ovA) = vault.claimTokens(tok);
        vm.prank(humanB);
        (uint256 tokB, uint256 ovB) = vault.claimTokens(tok);

        // Vault has 0 shares remaining and at most 1 wei rounding dust left
        (,,,,,,, uint256 shRem, uint256 tRem) = vault.pools(tok);
        assertEq(shRem, 0);
        assertEq(tRem, 0);
        assertEq(IERC20(tok).balanceOf(humanA), tokA);
        assertEq(IERC20(tok).balanceOf(humanB), tokB);
        assertLe(ovA + ovB, uint256(depA) + uint256(depB));
    }
}
