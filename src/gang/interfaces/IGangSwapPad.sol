// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IGangGradRewardBase} from "./IGangGradReward.sol";

/// @notice GangLaunchpad 3.0's GangSwap curve tokens, served by Pad3GangSwapModule.
///         A GangSwap curve token is `kindOf` 4: on its curve it trades as a kind-1 token (same entries, fee, gate,
///         cap, agent window); at graduation it moves into a GangSwap pair (GangSwapMigrator) instead of a Pancake V2
///         pair. After graduation `getTokenInfo` reports status 4 (STATUS_GANGSWAP), the GangSwap pair and a 1% fee.
///         Each quote has its own GangSwap version. No tax, vault, promoter share or base. The creator can fund a
///         graduation reward in the curve's quote.
interface IGangSwapPad {
    event GangSwapMigratorSet(address indexed migrator);
    event GangSwapMigratorSetFor(address indexed quote, address indexed migrator);
    /// @notice A GangSwap curve token (kindOf 4) was created; its other create events are kind 1's (review 4 #4).
    ///         `migrator`: the GangSwap version it graduates through, for good.
    event GangSwapCreated(address indexed token, address indexed migrator);

    /// @notice The migrator does not list this pad, uses a different quote, or is not `wired()`.
    error WrongGangSwapMigrator();
    /// @notice `createGangSwap` while no GangSwap migrator is set.
    error GangSwapNotOpen();
    /// @notice `createGangSwap` named another version than the pad's current one (the owner switched in between).
    error GangSwapVersionChanged(address current);
    /// @notice A WBNB quoted create must not supply a reference pool.
    error GangSwapUnexpectedRefPool();
    /// @notice The non-WBNB quote has no fixed graduation amount in the QuoteRegistry.
    error GangSwapQuoteNeedsFixedGrad();

    /// @notice Owner: the GangSwapMigrator (a GangSwap version) tokens created from now on graduate through. Every
    ///         version must keep the V2 pair interface, the 1% fee and the virtual reserve (getTokenInfo reports them). Tokens
    ///         created before keep theirs. 0 closes `createGangSwap`. It must list this pad (a migrator that does not would make every such graduation revert), take WBNB and be `wired()`.
    function setGangSwapMigrator(address migrator) external;

    /// @notice The GangSwapMigrator new tokens get (address(0) = `createGangSwap` closed).
    function gangSwapMigrator() external view returns (address);

    /// @notice The GangSwapMigrator `token` graduates through, fixed at its create (address(0) = not a GangSwap token).
    function gangSwapMigratorOf(address token) external view returns (address);

    /// @notice `createWithGradTarget(name, symbol, logoURI, metaURI, WBNB, 0, no tax, gradBnb)`, except the token is
    ///         `kindOf` 4 and graduates into GangSwap. `gradBnb` one of GRAD_BNB_TIERS;
    ///         `migrator` the version the creator expects, the pad's `gangSwapMigrator()` (GangSwapVersionChanged else). Also through `createWithSalt`
    ///         and `createWithAgentWindow`.
    function createGangSwap(
        string calldata name,
        string calldata symbol,
        string calldata logoURI,
        string calldata metaURI,
        uint256 gradBnb,
        address migrator
    ) external returns (address token);

    /// @notice `createGangSwap` plus a graduation reward (IGangGradReward: same config, rules, claims, refund and sweep as
    ///         a kind-1 token's). `cfg.seed` is pulled from the creator in WBNB (approve the pad first). Needs both
    ///         switches open: the pad's `gangSwapMigrator()` and the graduation reward's. `cfg.carryBps`,
    ///         `cfg.promoteBps` and `cfg.promoteWindow` must be 0 (BadGradConfig): a GangSwap token takes no countdown
    ///         module and no promoter share, so what nobody claims goes back to the creator. Also through
    ///         `createWithSalt` and `createWithAgentWindow`.
    function createGangSwapWithGradReward(
        string calldata name,
        string calldata symbol,
        string calldata logoURI,
        string calldata metaURI,
        uint256 gradBnb,
        address migrator,
        IGangGradRewardBase.GradConfig calldata cfg
    ) external returns (address token);

    /// @notice Set the version for new tokens in this quote. Zero closes the quote regardless of its registry settings.
    ///         Opening a non-WBNB quote requires an eligible listed quote with a fixed graduation amount.
    ///         A nonzero migrator must list the pad and be wired.
    function setGangSwapMigratorFor(address quote, address migrator) external;

    function gangSwapMigratorFor(address quote) external view returns (address);

    /// @notice Create an untaxed GangSwap curve. A non-WBNB target uses the registry's fixed graduation amount
    ///         scaled to the chosen tier. An optional reference pool is validated and recorded.
    function createGangSwapQuoted(
        string calldata name,
        string calldata symbol,
        string calldata logoURI,
        string calldata metaURI,
        address quote,
        address refPool,
        uint256 gradBnb,
        address migrator
    ) external returns (address token);

    /// @notice Create a quoted GangSwap curve with a graduation reward paid in the same quote.
    function createGangSwapQuotedWithGradReward(
        string calldata name,
        string calldata symbol,
        string calldata logoURI,
        string calldata metaURI,
        address quote,
        address refPool,
        uint256 gradBnb,
        address migrator,
        IGangGradRewardBase.GradConfig calldata cfg
    ) external returns (address token);
}
