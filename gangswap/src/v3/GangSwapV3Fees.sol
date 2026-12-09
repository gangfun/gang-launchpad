// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {
    IGangSwapV2Factory,
    IGangSwapV2Pair,
    IGangSwapV2PadView,
    IGangSwapV2FeeBucket
} from "../v2/interfaces/IGangSwapV2.sol";
import {IGangSwapV3Boost, IGangSwapV3MigratorView} from "./interfaces/IGangSwapV3.sol";

/// @title GangSwapV3Fees — multi-quote fee collector with per-quote platform isolation
/// @notice Same boost-window fee split as GangSwapV2Fees (100% platform through the first collection after the boost
///         window + 60s grace, then 70% creator / 30% platform), generalized to serve arbitrary quote tokens on the
///         shared multi-quote factory. Pending platform fees are accounted per quote (`pendingPlatformOf[quote]`) and
///         flushed non-blockingly, so one paused or broken quote never stalls any other quote.
contract GangSwapV3Fees is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant CREATOR_BPS = 7_000;
    uint256 public constant GRACE = 60;
    uint256 internal constant BPS = 10_000;

    IGangSwapV2Factory public immutable factory;
    IGangSwapV3MigratorView public immutable migrator;
    IGangSwapV2FeeBucket public immutable bucket;
    address public immutable boost;

    mapping(address token => uint256) public creatorFeeOf;
    mapping(address token => bool) public windowClosed;
    mapping(address quote => uint256) public pendingPlatformOf;

    error ZeroAddress();
    error UnknownPair();
    error NotCreator();
    error OnlyBoost();
    error ZeroAmount();

    event FeesCollected(
        address indexed pair, address indexed token, address indexed quote, uint256 amount, uint256 toCreator
    );
    event WindowClosed(address indexed token);
    event PlatformFlushed(address indexed quote, uint256 amount);
    event PlatformDeferred(address indexed quote, uint256 pending);
    event CreatorFeeClaimed(address indexed token, address indexed creator, address to, address quote, uint256 amount);

    constructor(address factory_, address migrator_, address bucket_, address boost_) {
        if (factory_ == address(0) || migrator_ == address(0) || bucket_ == address(0) || boost_ == address(0)) {
            revert ZeroAddress();
        }
        factory = IGangSwapV2Factory(factory_);
        migrator = IGangSwapV3MigratorView(migrator_);
        bucket = IGangSwapV2FeeBucket(bucket_);
        boost = boost_;
    }

    function collect(address pair) external nonReentrant returns (uint256 amount) {
        address quote;
        (amount,, quote) = _collect(pair, false);
        _flushPlatform(quote);
    }

    /// @notice Books the pair's full fee to the platform from a buy-back step.
    function collectBoost(address pair) external nonReentrant returns (uint256 amount) {
        if (msg.sender != boost) revert OnlyBoost();
        (amount,,) = _collect(pair, true);
    }

    function flushPlatform(address quote) external nonReentrant {
        if (quote == address(0)) revert ZeroAddress();
        _flushPlatform(quote);
    }

    /// @notice The creator of `token` claims everything booked for it (collecting its pair first) to `to`.
    ///         The closing claim returns zero when there is nothing to pay.
    function claim(address token, address to) external nonReentrant returns (uint256 amount) {
        if (to == address(0)) revert ZeroAddress();
        address pair = migrator.pairOf(token);
        if (pair == address(0)) revert UnknownPair();
        (, bool platformOnly, address quote) = _collect(pair, false);
        if (msg.sender != creatorOf(token, pair)) revert NotCreator();
        amount = creatorFeeOf[token];
        if (amount == 0) {
            if (!platformOnly) revert ZeroAmount();
        } else {
            creatorFeeOf[token] = 0;
            IERC20(quote).safeTransfer(to, amount);
            emit CreatorFeeClaimed(token, msg.sender, to, quote, amount);
        }
        _flushPlatform(quote);
    }

    function creatorOf(address token, address pair) public view returns (address creator) {
        (creator,,,,,,,,,,,) = IGangSwapV2PadView(migrator.padOf(pair)).curves(token);
    }

    function _inWindow(address token) private view returns (bool) {
        (, uint64 lastStepAt,,,, uint128 left) = IGangSwapV3Boost(boost).boosts(token);
        return left > 0 || block.timestamp < uint256(lastStepAt) + GRACE;
    }

    function _collect(address pair, bool forcePlatformOnly)
        private
        returns (uint256 amount, bool platformOnly, address quote)
    {
        address t0 = IGangSwapV2Pair(pair).token0();
        address t1 = IGangSwapV2Pair(pair).token1();
        if (factory.getPair(t0, t1) != pair) revert UnknownPair();
        bool q0 = IGangSwapV2Pair(pair).quoteIs0();
        quote = q0 ? t0 : t1;
        address token = q0 ? t1 : t0;

        platformOnly = forcePlatformOnly || !windowClosed[token];
        if (!forcePlatformOnly && platformOnly && !_inWindow(token)) {
            windowClosed[token] = true;
            emit WindowClosed(token);
        }

        uint256 before = IERC20(quote).balanceOf(address(this));
        IGangSwapV2Pair(pair).claimFees();
        amount = IERC20(quote).balanceOf(address(this)) - before;
        if (amount == 0) return (0, platformOnly, quote);

        uint256 toCreator;
        if (!platformOnly) {
            toCreator = (amount * CREATOR_BPS) / BPS;
            creatorFeeOf[token] += toCreator;
        }
        pendingPlatformOf[quote] += amount - toCreator;
        emit FeesCollected(pair, token, quote, amount, toCreator);
    }

    function _flushPlatform(address quote) private {
        uint256 amount = pendingPlatformOf[quote];
        if (amount == 0) return;
        if (!_tryForceApprove(quote, address(bucket), amount)) {
            emit PlatformDeferred(quote, amount);
            return;
        }
        try bucket.notifyAccrual(quote, amount) {
            pendingPlatformOf[quote] = 0;
            emit PlatformFlushed(quote, amount);
        } catch {
            emit PlatformDeferred(quote, amount);
        }
        _tryForceApprove(quote, address(bucket), 0);
    }

    /// @dev Non-reverting variant of SafeERC20.forceApprove so a broken quote's approve never blocks creator claims.
    function _tryForceApprove(address token, address spender, uint256 value) private returns (bool) {
        if (_callApprove(token, spender, value)) return true;
        if (value != 0 && _callApprove(token, spender, 0)) {
            return _callApprove(token, spender, value);
        }
        return false;
    }

    function _callApprove(address token, address spender, uint256 value) private returns (bool) {
        (bool ok, bytes memory ret) = token.call(abi.encodeCall(IERC20.approve, (spender, value)));
        if (!ok) return false;
        if (ret.length == 0) return true;
        if (ret.length < 32) return false;
        uint256 word;
        assembly ("memory-safe") {
            word := mload(add(ret, 32))
        }
        return word == 1;
    }
}
