// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {GangClaimModule} from "./GangClaimModule.sol";
import {IGangPad} from "./interfaces/IGangPad.sol";

interface IClaimVanityPad {
    function vanityDeployer() external view returns (address);
}

interface IClaimModuleLister {
    function handler() external view returns (address);
    function listModule(address module, string calldata label) external;
}

/// @title GangClaimModuleFactory — clones a Claim-or-Burn tax recipient for one V3 token in one call
/// @notice Only Agent ID holders may create a claim module (matching V3 token creation). The token address must be a
///         fresh CREATE2 (abcd) address from the pad's vanity deployer (audit 2026-11-11 M-1). Once cloned, the module
///         is automatically listed on GangTaxHandler via GangHandlerAdmin.
/// @dev No owner, not upgradeable. Safe lists this factory on GangHandlerAdmin via `setFactory(factory, true)`.
contract GangClaimModuleFactory {
    string public constant LABEL = "claim-burn-v1";

    address public immutable pad;
    address public immutable admin;
    address public immutable registry;
    /// @notice The GangClaimModule implementation every clone runs.
    address public immutable implementation;

    address[] internal _all;

    event Created(
        address indexed dev,
        address indexed module,
        address indexed token,
        address claimQuote,
        uint8 platform,
        bytes32 targetIdHash,
        uint64 claimDuration,
        uint16 creatorBps,
        address payee
    );

    error ZeroAddress();
    error WrongHandler();
    error NotAgent();
    error NoVanityDeployer();
    error BadToken();

    /// @param gangQuote_ The platform's GANG quote (0: none).
    constructor(address pad_, address admin_, address registry_, address gangQuote_) {
        if (pad_ == address(0) || admin_ == address(0) || registry_ == address(0)) revert ZeroAddress();
        if (IClaimModuleLister(admin_).handler() != IGangPad(pad_).taxHandler()) revert WrongHandler();
        pad = pad_;
        admin = admin_;
        registry = registry_;
        implementation = address(new GangClaimModule(pad_, registry_, gangQuote_));
    }

    function create(
        address token,
        address claimQuote,
        uint8 platform,
        bytes32 targetIdHash,
        uint64 claimDuration,
        uint16 creatorBps,
        address payee,
        bytes32 salt
    ) external returns (address module) {
        if (!IGangPad(pad).isAgent(msg.sender)) revert NotAgent();
        if (!vanityEnabled()) revert NoVanityDeployer();
        if (uint16(uint160(token)) != 0xabcd || token.code.length != 0) revert BadToken();
        module = Clones.cloneDeterministic(implementation, _saltOf(msg.sender, salt));
        GangClaimModule(module)
            .initialize(msg.sender, token, claimQuote, platform, targetIdHash, claimDuration, creatorBps, payee);
        IClaimModuleLister(admin).listModule(module, LABEL);
        _all.push(module);
        emit Created(
            msg.sender,
            module,
            token,
            claimQuote,
            platform,
            targetIdHash,
            claimDuration,
            creatorBps,
            GangClaimModule(module).payee()
        );
    }

    function vanityEnabled() public view returns (bool) {
        try IClaimVanityPad(pad).vanityDeployer() returns (address d) {
            return d != address(0);
        } catch {
            return false;
        }
    }

    function predict(address dev, bytes32 salt) external view returns (address) {
        return Clones.predictDeterministicAddress(implementation, _saltOf(dev, salt));
    }

    function modules() external view returns (address[] memory) {
        return _all;
    }

    function count() external view returns (uint256) {
        return _all.length;
    }

    function _saltOf(address dev, bytes32 salt) internal pure returns (bytes32) {
        return keccak256(abi.encode(dev, salt));
    }
}
