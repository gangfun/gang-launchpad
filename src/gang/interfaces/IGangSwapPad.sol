// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IGangGradRewardBase} from "./IGangGradReward.sol";

/// @notice GangLaunchpad 3.0's GangSwap curve tokens, served by Pad3GangSwapModule.
///         A GangSwap curve token is `kindOf` 4: on its curve it trades as a kind-1 token (same entries, fee, gate,
///         cap, agent window); at graduation it moves into a GangSwap pair (GangSwapMigrator) instead of a Pancake V2
///         pair. After graduation `getTokenInfo` reports status 4 (STATUS_GANGSWAP), the GangSwap pair and a 1% fee.
///         A dedicated per-quote version (e.g. WBNB, GANG) or the shared multi-quote v3 `defaultMigrator` serves each
///         eligible quote. No tax, vault, promoter share or base. The creator can fund a graduation reward in the
///         curve's quote.
interface IGangSwapPad {
    event GangSwapMigratorSet(address indexed migrator);
    event GangSwapMigratorSetFor(address indexed quote, address indexed migrator);
    event GangSwapDefaultMigratorSet(address indexed migrator);
    event GangSwapAnyQuoteSet(bool allowAny, uint128 minDepthBnb);
    event GangSwapQuoteBlockedSet(address indexed quote, bool blocked);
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
    /// @notice Invalid GangSwap multi-quote configuration (e.g. minDepthBnb below PadCommon.MIN_REF_DEPTH_BNB).
    error BadGangSwapConfig();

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

    /// @notice Set the version for new tokens in this quote. Zero closes the quote regardless of its registry settings
    ///         (and blocks fallback to `defaultMigrator` until explicitly unblocked). Opening a non-WBNB quote requires
    ///         an eligible listed quote with a fixed graduation amount, and clears any block on that quote.
    ///         A nonzero migrator must list the pad and be wired.
    function setGangSwapMigratorFor(address quote, address migrator) external;

    function gangSwapMigratorFor(address quote) external view returns (address);

    /// @notice Owner: set the shared multi-quote GangSwap v3 migrator (`migrator.quote() == address(0)`).
    ///         Zero disables the shared multi-quote path without affecting dedicated per-quote migrators.
    function setGangSwapDefaultMigrator(address migrator) external;

    function gangSwapDefaultMigrator() external view returns (address);

    /// @notice Owner: toggle permissionless quote access on `defaultMigrator` and configure its minimum reference-pool
    ///         depth (BNB equivalent; passing 0 selects the default 20 BNB). When `allowAny` is false, only
    ///         QuoteRegistry-listed quotes can use `defaultMigrator`. `gangSwapAnyQuoteConfig` returns the effective floor.
    function setGangSwapAnyQuote(bool allowAny, uint128 minDepthBnb) external;

    function gangSwapAnyQuoteConfig() external view returns (bool allowAny, uint128 minDepthBnb);

    /// @notice Owner: block or unblock a specific non-WBNB quote on GangSwap without delisting it from QuoteRegistry.
    function setGangSwapQuoteBlocked(address quote, bool blocked) external;

    function gangSwapQuoteBlocked(address quote) external view returns (bool);

    /// @notice Create an untaxed GangSwap curve. Dedicated single-quote migrators require a fixed graduation amount in
    ///         QuoteRegistry (with an optional reference pool); the shared `defaultMigrator` uses a fixed graduation
    ///         amount when set, or dynamic `refPool` pricing (1 BNB depth floor for listed quotes, `effectiveMinDepthBnb`
    ///         for unquoted creates when `allowAnyQuote` is enabled).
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
