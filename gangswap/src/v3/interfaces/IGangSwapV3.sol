// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {
    IGangSwapV2Factory,
    IGangSwapV2Pair,
    IGangSwapV2BoostFees,
    IGangSwapV2PadView,
    IGangSwapV2FeeBucket
} from "../../v2/interfaces/IGangSwapV2.sol";

interface IGangSwapV3Boost {
    function register(address token, address pair, address quote, uint256 v) external;
    function boosts(address token)
        external
        view
        returns (address pair, uint64 lastStepAt, bool quoteIs0, address quote, uint128 v, uint128 left);
}

interface IGangSwapV3MigratorView {
    function padOf(address pair) external view returns (address);
    function pairOf(address token) external view returns (address);
}
