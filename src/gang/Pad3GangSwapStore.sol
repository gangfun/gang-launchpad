// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {QuoteRegistry} from "../launchpad-v2/QuoteRegistry.sol";

/// @title Pad3GangSwapStore — GangLaunchpad 3.0's GangSwap curve tokens (docs/SPEC-GANGSWAP-2026-11-22.md), in their
///        own ERC-7201 namespace
/// @notice A GangSwap curve token (`kindOf` 4) trades on its curve exactly as a kind-1 token; at graduation it migrates
///         through its own GangSwapMigrator, fixed at its create (GangSwapMigrator: a GangSwap pair with a virtual reserve, the rest to its buy-back)
///         instead of `Config.migrator`, and is never taxed (no `setPair`). It can fund a graduation reward but
///         binds no other module. Pad3GangSwapModule sets the version for each quote (or the shared multi-quote v3
///         default migrator), and CurveLogic3 records it at creation and reads it at graduation, all in the proxy's storage.
///         UPGRADES: members are only ever appended at the end (never reordered, retyped or removed) and SLOT never
///         changes; test/gang3/Pad3GangSwap.t.sol pins both.
library Pad3GangSwapStore {
    /// @dev `kindOf` of a GangSwap curve token (1 = curve, 2 = 打新, 3 = 铸币飞轮).
    uint8 internal constant KIND = 4;
    /// @dev Default reference-pool depth floor (in BNB equivalent) for unquoted permissionless GangSwap creates.
    uint256 internal constant DEFAULT_ANY_QUOTE_MIN_DEPTH_BNB = 20 ether;

    /// @custom:storage-location erc7201:gang.pad3.gangswap
    struct Layout {
        /// @dev The version new WBNB tokens get (0 = closed).
        address migrator;
        /// @dev The version a GangSwap curve token graduates through, fixed at create (0 = not a GangSwap token).
        mapping(address token => address) tokenMigrator;
        /// @dev Dedicated per-quote version for non-WBNB quotes (e.g. GANG v2; 0 = fall back to defaultMigrator).
        mapping(address quote => address migrator) quoteMigrator;
        /// @dev Shared multi-quote GangSwap v3 migrator (`migrator.quote() == address(0)`). 0 = disabled.
        address defaultMigrator;
        /// @dev False (default): `defaultMigrator` serves QuoteRegistry-listed quotes only.
        ///      True: any eligible 18-decimal ERC-20 meeting `anyQuoteMinDepthBnb` may use `defaultMigrator`.
        bool allowAnyQuote;
        /// @dev Min reference-pool depth in BNB for unquoted creates; 0 uses DEFAULT_ANY_QUOTE_MIN_DEPTH_BNB.
        uint128 anyQuoteMinDepthBnb;
        /// @dev Quotes explicitly blocked on GangSwap (overrides `quoteMigrator` and `defaultMigrator`).
        mapping(address quote => bool) quoteBlocked;
    }

    function effectiveMinDepthBnb() internal view returns (uint256) {
        uint128 d = layout().anyQuoteMinDepthBnb;
        return d == 0 ? DEFAULT_ANY_QUOTE_MIN_DEPTH_BNB : uint256(d);
    }

    function migratorFor(address quote, address wbnb, address quoteRegistry) internal view returns (address) {
        if (quote == address(0)) return address(0);
        Layout storage l = layout();
        if (quote == wbnb) return l.migrator;
        if (l.quoteBlocked[quote]) return address(0);
        address dedicated = l.quoteMigrator[quote];
        if (dedicated != address(0)) return dedicated;
        if (l.defaultMigrator == address(0)) return address(0);
        if (!l.allowAnyQuote && !QuoteRegistry(quoteRegistry).isQuoted(quote)) return address(0);
        return l.defaultMigrator;
    }

    /// @dev keccak256(abi.encode(uint256(keccak256("gang.pad3.gangswap")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant SLOT = 0x0fa245e530fbebe86ae83a9320d4e2f402f8d74684729a02445dda5fc9dc4200;

    function layout() internal pure returns (Layout storage l) {
        bytes32 s = SLOT;
        assembly ("memory-safe") {
            l.slot := s
        }
    }

    /// @dev The migrator `token` graduates through when it is a GangSwap curve token, else address(0).
    function migratorOf(address token) internal view returns (address) {
        return layout().tokenMigrator[token];
    }
}
