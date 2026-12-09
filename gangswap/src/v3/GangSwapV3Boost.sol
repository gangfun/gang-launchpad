// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IGangSwapV2Pair, IGangSwapV2Factory, IGangSwapV2BoostFees} from "../v2/interfaces/IGangSwapV2.sol";

/// @title GangSwapV3Boost — multi-quote scheduled buy-back-and-burn after graduation
/// @notice Same schedule and cap mechanics as GangSwapV2Boost, storing each token's quote address so one deployment
///         serves all quotes on the shared multi-quote factory. Measures actual quote received by the pair so a quote
///         that later activates a transfer fee does not permanently brick buy-back steps.
contract GangSwapV3Boost is ReentrancyGuard {
    using SafeERC20 for IERC20;
    using SafeCast for uint256;

    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;
    uint256 public constant STEPS = 40;
    uint256 public constant STEP_GAP = 8; // seconds; block.timestamp is whole seconds
    uint256 public constant CAP_BPS = 50; // 0.5% of the effective quote reserve
    /// @dev Fold remaining dust into the step when the whole remainder fits under the cap.
    uint256 public constant DUST_DIV = 400;
    uint256 internal constant BPS = 10_000;

    address public immutable migrator;
    IGangSwapV2Factory public immutable factory;

    struct Boost {
        address pair;
        uint64 lastStepAt;
        bool quoteIs0;
        address quote;
        uint128 v;
        uint128 left;
    }

    mapping(address token => Boost) public boosts;

    error OnlyMigrator();
    error AlreadyRegistered();
    error ZeroAddress();
    error NothingLeft();
    error TooEarly();
    error NothingToBuy();

    event BoostRegistered(address indexed token, address indexed pair, address indexed quote, uint256 v);
    event BoostStep(address indexed token, uint256 quoteIn, uint256 tokensBurned, uint256 left);

    constructor(address migrator_, address factory_) {
        if (migrator_ == address(0) || factory_ == address(0)) revert ZeroAddress();
        migrator = migrator_;
        factory = IGangSwapV2Factory(factory_);
    }

    function fees() external view returns (address) {
        return factory.fees();
    }

    /// @notice Called by the migrator at graduation after transferring `v` of `quote` here.
    function register(address token, address pair, address quote, uint256 v) external {
        if (msg.sender != migrator) revert OnlyMigrator();
        if (token == address(0) || pair == address(0) || quote == address(0)) revert ZeroAddress();
        Boost storage b = boosts[token];
        if (b.pair != address(0)) revert AlreadyRegistered();
        b.pair = pair;
        b.quoteIs0 = IGangSwapV2Pair(pair).quoteIs0();
        b.quote = quote;
        b.v = v.toUint128();
        b.left = v.toUint128();
        emit BoostRegistered(token, pair, quote, v);
    }

    /// @notice The quote the next step would spend, and whether it can run now.
    function nextStep(address token) public view returns (uint256 quoteIn, bool ready) {
        Boost memory b = boosts[token];
        if (b.left == 0) return (0, false);
        uint256 rq = _quoteReserve(b);
        quoteIn = _stepSize(b, rq);
        ready = b.lastStepAt == 0 || block.timestamp >= uint256(b.lastStepAt) + STEP_GAP;
    }

    /// @notice One buy-back step for `token`: buys from its pair and sends what arrives to 0xdead.
    function step(address token) external nonReentrant returns (uint256 quoteIn, uint256 tokensOut) {
        Boost storage b = boosts[token];
        if (b.left == 0) revert NothingLeft();
        if (b.lastStepAt != 0 && block.timestamp < uint256(b.lastStepAt) + STEP_GAP) revert TooEarly();

        Boost memory m = b;
        IGangSwapV2Pair pair = IGangSwapV2Pair(m.pair);
        quoteIn = _stepSize(m, _quoteReserve(m));

        b.left = m.left - quoteIn.toUint128();
        b.lastStepAt = block.timestamp.toUint64();

        uint256 pairQuoteBefore = IERC20(m.quote).balanceOf(m.pair);
        IERC20(m.quote).safeTransfer(m.pair, quoteIn);
        uint256 actualIn = IERC20(m.quote).balanceOf(m.pair) - pairQuoteBefore;
        if (actualIn == 0) revert NothingToBuy();

        tokensOut = pair.getAmountOut(actualIn, m.quote);
        if (tokensOut == 0) revert NothingToBuy();

        if (m.quoteIs0) pair.swap(0, tokensOut, DEAD, "");
        else pair.swap(tokensOut, 0, DEAD, "");
        IGangSwapV2BoostFees(factory.fees()).collectBoost(m.pair);

        emit BoostStep(token, quoteIn, tokensOut, b.left);
    }

    function _quoteReserve(Boost memory b) private view returns (uint256) {
        (uint112 r0, uint112 r1,) = IGangSwapV2Pair(b.pair).getReserves();
        return b.quoteIs0 ? r0 : r1;
    }

    function _stepSize(Boost memory b, uint256 rq) private pure returns (uint256 s) {
        uint256 left = b.left;
        s = b.v / STEPS;
        uint256 cap = (rq * CAP_BPS) / BPS;
        if (cap < s) s = cap;
        if (s == 0) s = 1;
        if (s > left || (left <= cap && left - s < b.v / DUST_DIV)) s = left;
    }
}
