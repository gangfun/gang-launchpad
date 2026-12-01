// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IGangPadBondView} from "./GangBond.sol";
import {IGangPad} from "./interfaces/IGangPad.sol";
import {IGangAgentWindow} from "./interfaces/IGangAgentWindow.sol";

interface IPreGateWBNB {
    function deposit() external payable;
    function withdraw(uint256 wad) external;
}

interface IPreGateArenaView {
    function arenaOfToken(address token) external view returns (uint64);
}

/// @title GangPreGateVault (玻璃房开闸蓄水池 · Agent-Window Pre-Gate Batch Buyer)
/// @notice Zero-upgrade companion vault for GangLaunchpad 3.0 curve tokens created with an Agent window
///         (`agentOpenAt(token) != 0`).
///         - During the Agent window (`block.timestamp < openAt`): any regular BSC wallet (no Agent ID required)
///           queues BNB (or the token's ERC-20 quote) via `depositBnb` / `depositQuote`. Depositors may freely
///           `cancel` until `openAt - LOCK_BEFORE_OPEN` (30 seconds before open, preventing fake queue spoofing).
///         - At `openAt` (within `[openAt, openAt + EXEC_GRACE)`): anyone (typically the keeper) calls
///           `execute(token, minTokensOut)`, pooling all queued funds into ONE atomic `pad.buy`. Every depositor
///           shares the exact same fair average entry price with zero intra-batch front-running or sandwiching.
///         - If the token already graduated inside the Agent window, or `EXEC_GRACE` (5 minutes) passes without
///           execution, the pool switches to `REFUND_ONLY` (never buys into PancakeSwap) and depositors withdraw 100%.
///         - Post-execution settlement (respecting GangToken's pre-graduation transfer lock):
///           * Once graduated: depositors call `claimTokens(token)` for pro-rata spot tokens + any oversubscription
///             overflow refund.
///           * While still on the curve: depositors may exit pro-rata back to BNB/quote anytime via `exitOnCurve`.
/// @dev No owner, not upgradeable, strict per-token accounting isolation via exact balance deltas.
///      docs/SPEC-PREGATE-VAULT-2026-12-01.md.
contract GangPreGateVault is ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum State {
        IDLE,
        QUEUING,
        EXECUTED,
        REFUND_ONLY
    }

    uint8 internal constant KIND_CURVE = 1;
    uint8 public constant REASON_GRADUATED_BEFORE_OPEN = 1;
    uint8 public constant REASON_EXEC_EXPIRED = 2;

    /// @notice Cancellations lock 30 seconds before open so displayed queue depth cannot be spoofed and pulled.
    uint40 public constant LOCK_BEFORE_OPEN = 30 seconds;
    /// @notice Keeper priority window at `openAt` so the keeper executes with a tight `minTokensOut` quote before
    ///         permissionless fallback opens (prevents third-party `minTokensOut = 0` sandwich griefing).
    uint40 public constant KEEPER_PRIORITY = 30 seconds;
    /// @notice If unexecuted 5 minutes past `openAt`, everyone may cancel with zero loss (never stuck).
    uint40 public constant EXEC_GRACE = 5 minutes;
    /// @notice Minimum total deposit per wallet for WBNB-quoted tokens to deter dust spam.
    uint256 public constant MIN_BNB_DEPOSIT = 0.01 ether;

    address public immutable pad;
    address public immutable wbnb;
    /// @notice Optional priority keeper (`address(0)` disables the priority window for fully permissionless mode).
    address public immutable keeper;

    struct Pool {
        State state;
        address quote;
        uint40 openAt;
        uint32 depositorCount;
        uint256 totalDeposited;
        uint256 totalSpent;
        uint256 overflowRefund;
        uint256 sharesRemaining;
        uint256 tokensRemaining;
    }

    struct Position {
        uint256 deposited;
        uint256 shares;
        bool overflowClaimed;
    }

    mapping(address token => Pool) public pools;
    mapping(address token => mapping(address user => Position)) public positions;

    event Deposited(
        address indexed token, address indexed user, uint256 amount, uint256 totalDeposited, uint32 depositorCount
    );
    event Cancelled(
        address indexed token, address indexed user, uint256 amount, uint256 totalDeposited, uint32 depositorCount
    );
    event Executed(
        address indexed token,
        address indexed caller,
        uint256 totalDeposited,
        uint256 totalSpent,
        uint256 overflowRefund,
        uint256 tokensBought,
        bool graduated
    );
    event RefundOnly(address indexed token, uint8 reason);
    event ExitedOnCurve(
        address indexed token, address indexed user, uint256 shares, uint256 tokensSold, uint256 quoteOut
    );
    event TokensClaimed(
        address indexed token, address indexed user, uint256 shares, uint256 tokensOut, uint256 overflowOut
    );
    event OverflowClaimed(address indexed token, address indexed user, uint256 overflowOut);

    error ZeroAddress();
    error ZeroAmount();
    error OnlyWbnb();
    error NotCurve();
    error NoAgentWindow();
    error ArenaNotSupported();
    error WindowAlreadyOpen();
    error AlreadyGraduated();
    error NotWbnbQuote();
    error DepositTooSmall();
    error BadState();
    error NothingDeposited();
    error CancelLocked();
    error WindowNotOpen();
    error KeeperWindow();
    error NothingQueued();
    error NotGraduated();
    error InsufficientShares();
    error NothingToClaim();

    constructor(address pad_, address keeper_) {
        if (pad_ == address(0)) revert ZeroAddress();
        pad = pad_;
        wbnb = IGangPad(pad_).wbnb();
        keeper = keeper_;
    }

    /// @dev Only accept native BNB unwraps from WBNB.
    receive() external payable {
        if (msg.sender != wbnb) revert OnlyWbnb();
    }

    // ---------------------------------------------------------------- queuing (during Agent window)
    /// @notice Queue native BNB for a WBNB-quoted curve token during its Agent window (no Agent ID required).
    function depositBnb(address token) external payable nonReentrant {
        if (msg.value == 0) revert ZeroAmount();
        Pool storage p = _prepareQueue(token);
        if (p.quote != wbnb) revert NotWbnbQuote();

        Position storage pos = positions[token][msg.sender];
        if (pos.deposited + msg.value < MIN_BNB_DEPOSIT) revert DepositTooSmall();

        IPreGateWBNB(wbnb).deposit{value: msg.value}();
        _bookDeposit(token, p, pos, msg.value);
    }

    /// @notice Queue ERC-20 quote tokens for a curve token during its Agent window (no Agent ID required).
    function depositQuote(address token, uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        Pool storage p = _prepareQueue(token);
        address q = p.quote;

        uint256 before = IERC20(q).balanceOf(address(this));
        IERC20(q).safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = IERC20(q).balanceOf(address(this)) - before;
        if (received == 0) revert ZeroAmount();

        Position storage pos = positions[token][msg.sender];
        if (q == wbnb && pos.deposited + received < MIN_BNB_DEPOSIT) revert DepositTooSmall();
        _bookDeposit(token, p, pos, received);
    }

    /// @notice Withdraw queued deposit before lock window, or anytime if graduated early / expired / refund-only.
    function cancel(address token) external nonReentrant {
        Pool storage p = pools[token];
        Position storage pos = positions[token][msg.sender];
        uint256 amt = pos.deposited;
        if (amt == 0) revert NothingDeposited();

        if (p.state == State.QUEUING) {
            bool graduatedEarly = _isGraduated(token);
            bool execExpired = block.timestamp >= uint256(p.openAt) + EXEC_GRACE;
            bool beforeLock = block.timestamp + LOCK_BEFORE_OPEN < p.openAt;
            if (!beforeLock && !graduatedEarly && !execExpired) revert CancelLocked();
            if (graduatedEarly || execExpired) {
                p.state = State.REFUND_ONLY;
                emit RefundOnly(token, graduatedEarly ? REASON_GRADUATED_BEFORE_OPEN : REASON_EXEC_EXPIRED);
            }
        } else if (p.state != State.REFUND_ONLY) {
            revert BadState();
        }

        pos.deposited = 0;
        pos.shares = 0;
        p.totalDeposited -= amt;
        p.depositorCount -= 1;

        _sendQuote(p.quote, msg.sender, amt);
        emit Cancelled(token, msg.sender, amt, p.totalDeposited, p.depositorCount);
    }

    // ---------------------------------------------------------------- gate opening (atomic batch buy)
    /// @notice Execute ONE atomic `pad.buy` at `openAt` for all queued funds.
    ///         - If the token graduated before open, or past `openAt + EXEC_GRACE`, anyone may flip it to `REFUND_ONLY`.
    ///         - Otherwise, if `keeper != address(0)`, only `keeper` may execute during `[openAt, openAt + KEEPER_PRIORITY)`
    ///           so the batch buy carries a fresh slippage guard (`minTokensOut`); after `KEEPER_PRIORITY`, anyone may execute.
    function execute(address token, uint256 minTokensOut) external nonReentrant {
        Pool storage p = pools[token];
        if (p.state != State.QUEUING) revert BadState();
        uint256 totalDep = p.totalDeposited;
        if (totalDep == 0) revert NothingQueued();
        if (block.timestamp < p.openAt) revert WindowNotOpen();

        if (_isGraduated(token)) {
            p.state = State.REFUND_ONLY;
            emit RefundOnly(token, REASON_GRADUATED_BEFORE_OPEN);
            return;
        }
        if (block.timestamp >= uint256(p.openAt) + EXEC_GRACE) {
            p.state = State.REFUND_ONLY;
            emit RefundOnly(token, REASON_EXEC_EXPIRED);
            return;
        }
        if (keeper != address(0) && block.timestamp < uint256(p.openAt) + KEEPER_PRIORITY && msg.sender != keeper) {
            revert KeeperWindow();
        }

        address q = p.quote;
        uint256 qBefore = IERC20(q).balanceOf(address(this));
        uint256 tBefore = IERC20(token).balanceOf(address(this));

        IERC20(q).forceApprove(pad, totalDep);
        IGangPad(pad).buy(token, totalDep, minTokensOut);
        IERC20(q).forceApprove(pad, 0);

        uint256 qAfter = IERC20(q).balanceOf(address(this));
        uint256 spent = qBefore > qAfter ? qBefore - qAfter : 0;
        uint256 overflow = totalDep > spent ? totalDep - spent : 0;
        uint256 bought = IERC20(token).balanceOf(address(this)) - tBefore;

        p.state = State.EXECUTED;
        p.totalSpent = spent;
        p.overflowRefund = overflow;
        p.sharesRemaining = totalDep;
        p.tokensRemaining = bought;

        emit Executed(token, msg.sender, totalDep, spent, overflow, bought, _isGraduated(token));
    }

    // ---------------------------------------------------------------- post-execution settlement
    /// @notice While the token is still on the curve (pre-graduation), sell `shareAmount` pro-rata back to BNB/quote.
    function exitOnCurve(address token, uint256 shareAmount, uint256 minQuoteOut)
        external
        nonReentrant
        returns (uint256 quoteOut)
    {
        if (shareAmount == 0) revert ZeroAmount();
        Pool storage p = pools[token];
        if (p.state != State.EXECUTED) revert BadState();
        if (_isGraduated(token)) revert AlreadyGraduated();

        Position storage pos = positions[token][msg.sender];
        if (shareAmount > pos.shares) revert InsufficientShares();

        uint256 tokensToSell = (p.tokensRemaining * shareAmount) / p.sharesRemaining;
        if (tokensToSell == 0) revert ZeroAmount();

        pos.shares -= shareAmount;
        p.sharesRemaining -= shareAmount;
        p.tokensRemaining -= tokensToSell;

        address q = p.quote;
        uint256 qBefore = IERC20(q).balanceOf(address(this));
        IERC20(token).forceApprove(pad, tokensToSell);
        IGangPad(pad).sell(token, tokensToSell, minQuoteOut);
        IERC20(token).forceApprove(pad, 0);
        quoteOut = IERC20(q).balanceOf(address(this)) - qBefore;

        _sendQuote(q, msg.sender, quoteOut);
        emit ExitedOnCurve(token, msg.sender, shareAmount, tokensToSell, quoteOut);
    }

    /// @notice Once graduated, claim pro-rata spot tokens plus any unclaimed oversubscription refund in one tx.
    function claimTokens(address token) external nonReentrant returns (uint256 tokensOut, uint256 overflowOut) {
        Pool storage p = pools[token];
        if (p.state != State.EXECUTED) revert BadState();
        if (!_isGraduated(token)) revert NotGraduated();

        Position storage pos = positions[token][msg.sender];
        uint256 userShares = pos.shares;
        if (userShares > 0) {
            tokensOut = (p.tokensRemaining * userShares) / p.sharesRemaining;
            pos.shares = 0;
            p.sharesRemaining -= userShares;
            p.tokensRemaining -= tokensOut;
        }
        if (!pos.overflowClaimed && p.overflowRefund > 0 && pos.deposited > 0) {
            overflowOut = (p.overflowRefund * pos.deposited) / p.totalDeposited;
            pos.overflowClaimed = true;
        }
        if (tokensOut == 0 && overflowOut == 0) revert NothingToClaim();

        if (tokensOut > 0) IERC20(token).safeTransfer(msg.sender, tokensOut);
        if (overflowOut > 0) _sendQuote(p.quote, msg.sender, overflowOut);
        emit TokensClaimed(token, msg.sender, userShares, tokensOut, overflowOut);
    }

    /// @notice Claim oversubscription refund independently (if not already claimed via `claimTokens`).
    function claimOverflow(address token) external nonReentrant returns (uint256 overflowOut) {
        Pool storage p = pools[token];
        if (p.state != State.EXECUTED) revert BadState();
        Position storage pos = positions[token][msg.sender];
        if (pos.overflowClaimed || p.overflowRefund == 0 || pos.deposited == 0) revert NothingToClaim();

        overflowOut = (p.overflowRefund * pos.deposited) / p.totalDeposited;
        pos.overflowClaimed = true;
        if (overflowOut == 0) revert NothingToClaim();

        _sendQuote(p.quote, msg.sender, overflowOut);
        emit OverflowClaimed(token, msg.sender, overflowOut);
    }

    // ---------------------------------------------------------------- views
    function previewUser(address token, address user)
        external
        view
        returns (
            uint256 deposited,
            uint256 shares,
            uint256 estTokens,
            uint256 estOverflow,
            bool canCancel,
            bool canExitOnCurve,
            bool canClaimTokens
        )
    {
        Pool storage p = pools[token];
        Position storage pos = positions[token][user];
        deposited = pos.deposited;
        shares = pos.shares;
        bool grad = p.state != State.IDLE && _isGraduated(token);

        if (p.state == State.EXECUTED) {
            if (shares > 0 && p.sharesRemaining > 0) {
                estTokens = (p.tokensRemaining * shares) / p.sharesRemaining;
            }
            if (!pos.overflowClaimed && p.overflowRefund > 0 && deposited > 0) {
                estOverflow = (p.overflowRefund * deposited) / p.totalDeposited;
            }
            canExitOnCurve = !grad && shares > 0;
            canClaimTokens = grad && (estTokens > 0 || estOverflow > 0);
        } else if (deposited > 0) {
            if (p.state == State.REFUND_ONLY) {
                canCancel = true;
            } else if (p.state == State.QUEUING) {
                canCancel = (block.timestamp + LOCK_BEFORE_OPEN < p.openAt) || grad
                    || (block.timestamp >= uint256(p.openAt) + EXEC_GRACE);
            }
        }
    }

    /// @notice True when `execute` will perform the atomic batch buy (open, not graduated, within `EXEC_GRACE`).
    function canExecute(address token) external view returns (bool) {
        Pool storage p = pools[token];
        return p.state == State.QUEUING && p.totalDeposited > 0 && block.timestamp >= p.openAt
            && block.timestamp < uint256(p.openAt) + EXEC_GRACE && !_isGraduated(token);
    }

    /// @notice True when a queued pool is past `openAt` and either graduated early or exceeded `EXEC_GRACE`, so
    ///         calling `execute` (or any depositor calling `cancel`) flips it to `REFUND_ONLY`.
    function needsRefundFlip(address token) external view returns (bool) {
        Pool storage p = pools[token];
        return p.state == State.QUEUING && p.totalDeposited > 0 && block.timestamp >= p.openAt
            && (_isGraduated(token) || block.timestamp >= uint256(p.openAt) + EXEC_GRACE);
    }

    // ---------------------------------------------------------------- internal
    function _prepareQueue(address token) internal returns (Pool storage p) {
        p = pools[token];
        if (p.state == State.IDLE) {
            if (IGangPadBondView(pad).kindOf(token) != KIND_CURVE) revert NotCurve();
            try IPreGateArenaView(pad).arenaOfToken(token) returns (uint64 aid) {
                if (aid != 0) revert ArenaNotSupported();
            } catch {}
            uint40 openAt = IGangAgentWindow(pad).agentOpenAt(token);
            if (openAt == 0) revert NoAgentWindow();
            if (block.timestamp >= openAt) revert WindowAlreadyOpen();
            (, address q,,,,, bool grad,,,,,) = IGangPadBondView(pad).curves(token);
            if (grad) revert AlreadyGraduated();
            p.state = State.QUEUING;
            p.quote = q;
            p.openAt = openAt;
        } else if (p.state == State.QUEUING) {
            if (block.timestamp >= p.openAt) revert WindowAlreadyOpen();
            if (_isGraduated(token)) revert AlreadyGraduated();
        } else {
            revert BadState();
        }
    }

    function _bookDeposit(address token, Pool storage p, Position storage pos, uint256 amt) internal {
        if (pos.deposited == 0) p.depositorCount += 1;
        pos.deposited += amt;
        pos.shares += amt;
        p.totalDeposited += amt;
        emit Deposited(token, msg.sender, amt, p.totalDeposited, p.depositorCount);
    }

    function _isGraduated(address token) internal view returns (bool grad) {
        (,,,,,, grad,,,,,) = IGangPadBondView(pad).curves(token);
    }

    /// @dev For WBNB, unwrap and deliver native BNB; if recipient rejects native BNB, re-wrap and send WBNB so funds
    ///      are never stuck.
    function _sendQuote(address q, address to, uint256 amount) internal {
        if (amount == 0) return;
        if (q == wbnb) {
            IPreGateWBNB(wbnb).withdraw(amount);
            (bool ok,) = to.call{value: amount}("");
            if (!ok) {
                IPreGateWBNB(wbnb).deposit{value: amount}();
                IERC20(wbnb).safeTransfer(to, amount);
            }
        } else {
            IERC20(q).safeTransfer(to, amount);
        }
    }
}
