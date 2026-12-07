// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title Pad3GangSwapStore — GangLaunchpad 3.0's GangSwap curve tokens (docs/SPEC-GANGSWAP-2026-11-22.md), in their
///        own ERC-7201 namespace
/// @notice A GangSwap curve token (`kindOf` 4) trades on its curve exactly as a kind-1 token; at graduation it migrates
///         through its own GangSwapMigrator, fixed at its create (GangSwapMigrator: a GangSwap pair with a virtual reserve, the rest to its buy-back)
///         instead of `Config.migrator`, and is never taxed (no `setPair`). It can fund a graduation reward but
///         binds no other module. Pad3GangSwapModule sets the version for each quote, and CurveLogic3 records it
///         at creation and reads it at graduation, all in the proxy's storage.
///         UPGRADES: members are only ever appended at the end (never reordered, retyped or removed) and SLOT never
///         changes; test/gang3/Pad3GangSwap.t.sol pins both.
library Pad3GangSwapStore {
    /// @dev `kindOf` of a GangSwap curve token (1 = curve, 2 = 打新, 3 = 铸币飞轮).
    uint8 internal constant KIND = 4;

    /// @custom:storage-location erc7201:gang.pad3.gangswap
    struct Layout {
        /// @dev The version new WBNB tokens get (0 = closed).
        address migrator;
        /// @dev The version a GangSwap curve token graduates through, fixed at create (0 = not a GangSwap token).
        mapping(address token => address) tokenMigrator;
        /// @dev The version new tokens get for each non-WBNB quote (0 = closed).
        mapping(address quote => address migrator) quoteMigrator;
    }

    function migratorFor(address quote, address wbnb) internal view returns (address) {
        Layout storage l = layout();
        return quote == wbnb ? l.migrator : l.quoteMigrator[quote];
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
