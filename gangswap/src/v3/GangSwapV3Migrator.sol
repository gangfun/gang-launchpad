// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IGangSwapV2Factory, IGangSwapV2Pair} from "../v2/interfaces/IGangSwapV2.sol";
import {IGangSwapV3Boost} from "./interfaces/IGangSwapV3.sol";

interface IGangSwapV3BoostWiring {
    function migrator() external view returns (address);
    function fees() external view returns (address);
    function factory() external view returns (address);
}

interface IGangSwapV3FeesWiring {
    function factory() external view returns (address);
    function migrator() external view returns (address);
    function boost() external view returns (address);
}

/// @title GangSwapV3Migrator — multi-quote graduation into a shared GangSwap v2 factory/pair/router set
/// @notice Unlike GangSwapV2Migrator (single immutable quote), one deployment serves any eligible quote token.
///         `quote()` returns address(0) so Pad3GangSwapModule recognizes it strictly as a multi-quote migrator.
///         Exact-receipt checks guard against fee-on-transfer quotes or tokens at migration time.
contract GangSwapV3Migrator is Ownable2Step {
    using SafeERC20 for IERC20;

    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    IGangSwapV2Factory public immutable factory;
    IGangSwapV3Boost public immutable boost;

    mapping(address => bool) public launchpads;
    /// @notice The pad that graduated a pair (GangSwapV3Fees reads the creator from it).
    mapping(address pair => address pad) public padOf;
    /// @notice The GangSwap pair graduated for a token (GangSwapV3Fees uses it for `claim(token, to)`).
    mapping(address token => address pair) public pairOf;

    error OnlyLaunchpad();
    error NothingToMigrate();
    error ZeroAddress();
    error SameTokenAndQuote();
    error NotWired();
    error AlreadyMigrated();
    error FeeOnTransferToken();
    error FeeOnTransferQuote();

    event LaunchpadAdded(address indexed launchpad);
    event GangSwapMigrated(
        address indexed token,
        address indexed pair,
        address indexed pad,
        uint256 tokenAmount,
        uint256 seed,
        uint256 virtualReserve,
        uint256 lp
    );

    constructor(address owner_, address factory_, address boost_) Ownable(owner_) {
        if (factory_ == address(0) || boost_ == address(0)) revert ZeroAddress();
        factory = IGangSwapV2Factory(factory_);
        boost = IGangSwapV3Boost(boost_);
    }

    /// @notice Returns address(0) to distinguish this multi-quote migrator from single-quote v1/v2 migrators.
    function quote() external pure returns (address) {
        return address(0);
    }

    /// @notice Factory, boost and fees point back at this migrator and at each other.
    function wired() public view returns (bool) {
        address fees = factory.fees();
        return factory.migrator() == address(this) && IGangSwapV3BoostWiring(address(boost)).migrator() == address(this)
            && IGangSwapV3BoostWiring(address(boost)).factory() == address(factory)
            && IGangSwapV3BoostWiring(address(boost)).fees() == fees
            && IGangSwapV3FeesWiring(fees).factory() == address(factory)
            && IGangSwapV3FeesWiring(fees).migrator() == address(this)
            && IGangSwapV3FeesWiring(fees).boost() == address(boost);
    }

    function addLaunchpad(address launchpad) external onlyOwner {
        if (launchpad == address(0)) revert ZeroAddress();
        if (!wired()) revert NotWired();
        launchpads[launchpad] = true;
        emit LaunchpadAdded(launchpad);
    }

    /// @param tokenAmount the tokens the curve did not sell (TOTAL_SUPPLY - sold), already sent here
    /// @param quoteAmount the raise G, already sent here
    function migrate(address token, address quote_, uint256 tokenAmount, uint256 quoteAmount)
        external
        returns (address pair)
    {
        if (!launchpads[msg.sender]) revert OnlyLaunchpad();
        if (token == address(0) || quote_ == address(0)) revert ZeroAddress();
        if (token == quote_) revert SameTokenAndQuote();
        if (pairOf[token] != address(0)) revert AlreadyMigrated();
        if (tokenAmount == 0 || quoteAmount == 0) revert NothingToMigrate();

        // V rounded down: k0 = G x tokens >= V x supply, so the real quote never goes negative
        uint256 v = (quoteAmount * tokenAmount) / IERC20(token).totalSupply();
        uint256 seed = quoteAmount - v;
        if (v == 0 || seed == 0) revert NothingToMigrate();

        // Reverts if the pair exists; only this contract can create one (factory), only at graduation
        pair = factory.createPair(token, quote_, quote_, v);
        padOf[pair] = msg.sender;
        pairOf[token] = pair;

        uint256 pairTokBefore = IERC20(token).balanceOf(pair);
        IERC20(token).safeTransfer(pair, tokenAmount);
        if (IERC20(token).balanceOf(pair) - pairTokBefore != tokenAmount) revert FeeOnTransferToken();

        uint256 pairQuoteBefore = IERC20(quote_).balanceOf(pair);
        IERC20(quote_).safeTransfer(pair, seed);
        if (IERC20(quote_).balanceOf(pair) - pairQuoteBefore != seed) revert FeeOnTransferQuote();

        uint256 lp = IGangSwapV2Pair(pair).mint(DEAD);

        uint256 boostQuoteBefore = IERC20(quote_).balanceOf(address(boost));
        IERC20(quote_).safeTransfer(address(boost), v);
        if (IERC20(quote_).balanceOf(address(boost)) - boostQuoteBefore != v) revert FeeOnTransferQuote();

        boost.register(token, pair, quote_, v);

        emit GangSwapMigrated(token, pair, msg.sender, tokenAmount, seed, v, lp);
    }
}
