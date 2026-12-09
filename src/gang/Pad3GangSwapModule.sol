// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {QuoteRegistry} from "../launchpad-v2/QuoteRegistry.sol";
import {IGangLaunchpad} from "./interfaces/IGangLaunchpad.sol";
import {IGangLaunchpad3} from "./interfaces/IGangLaunchpad3.sol";
import {IGangAgentWindow} from "./interfaces/IGangAgentWindow.sol";
import {IGangGradRewardBase} from "./interfaces/IGangGradReward.sol";
import {IGangSwapPad} from "./interfaces/IGangSwapPad.sol";
import {CurveLogic3} from "./CurveLogic3.sol";
import {PadCommon} from "./PadCommon.sol";
import {Pad3AgentWindowStore} from "./Pad3AgentWindowStore.sol";
import {Pad3GangSwapStore} from "./Pad3GangSwapStore.sol";
import {Pad3GradStore} from "./Pad3GradStore.sol";
import {Pad3VanityStore} from "./Pad3VanityStore.sol";

/// @dev What `setGangSwapMigrator` checks on a GangSwapMigrator (gangswap/, another compiler project: not imported).
interface IGangSwapMigratorCheck {
    function launchpads(address pad) external view returns (bool);
    function quote() external view returns (address);
    function wired() external view returns (bool);
}

/// @notice The pad's GangSwap entries. Pad3Module delegatecalls this module in the proxy's storage.
/// @dev The ownership, reentrancy guard and storage mirror GangLaunchpad3.
contract Pad3GangSwapModule is
    IGangLaunchpad,
    IGangLaunchpad3,
    IGangGradRewardBase,
    IGangSwapPad,
    Ownable2Step,
    ReentrancyGuard
{
    uint8 public constant TOKEN_VERSION = 1;

    // ---------------------------------------------------------------- mirror of GangLaunchpad3's layout (slot 3 on)
    Config internal _config;
    mapping(address => address) internal bridgePoolOf;
    mapping(address router => bool) internal routers;
    mapping(address token => uint8) internal kindOf;
    mapping(address token => Curve) internal curves;
    mapping(address token => Sale) internal _sales;
    mapping(address token => mapping(address user => Position)) internal positions;
    mapping(address token => string) internal logoURIOf;
    mapping(address quote => uint256) internal owedFee;
    address[] internal allTokens;
    mapping(address token => uint256) internal creatorFeeOf;
    mapping(address token => uint256) internal gradTargetOf;
    mapping(address token => uint8) internal tokenVersionOf;
    mapping(address caller => bool) internal isCaller;

    // ---------------------------------------------------------------- the pad's dependencies (this module's copy)
    address internal immutable quoteRegistry;
    address internal immutable dividendVault;
    address internal immutable platformBucket;
    address internal immutable taxHandler;
    address internal immutable tokenDeployer;
    address internal immutable wbnb;

    constructor(
        address quoteRegistry_,
        address dividendVault_,
        address platformBucket_,
        address taxHandler_,
        address tokenDeployer_,
        address wbnb_
    ) Ownable(address(0xdEaD)) {
        if (
            quoteRegistry_ == address(0) || dividendVault_ == address(0) || platformBucket_ == address(0)
                || taxHandler_ == address(0) || tokenDeployer_ == address(0) || wbnb_ == address(0)
        ) revert ZeroAddress();
        quoteRegistry = quoteRegistry_;
        dividendVault = dividendVault_;
        platformBucket = platformBucket_;
        taxHandler = taxHandler_;
        tokenDeployer = tokenDeployer_;
        wbnb = wbnb_;
    }

    /// @inheritdoc IGangSwapPad
    function setGangSwapMigrator(address migrator_) external onlyOwner {
        _setGangSwapMigrator(wbnb, migrator_);
    }

    /// @inheritdoc IGangSwapPad
    function setGangSwapMigratorFor(address quote, address migrator_) external onlyOwner {
        if (quote == address(0)) revert QuoteNotAllowed();
        if (quote != wbnb && migrator_ != address(0)) {
            QuoteRegistry registry = QuoteRegistry(quoteRegistry);
            if (!registry.isQuoted(quote)) revert QuoteNotAllowed();
            PadCommon.requireQuote(_deps(), quote);
            if (registry.graduationAmount(quote) == 0) revert GangSwapQuoteNeedsFixedGrad();
        }
        _setGangSwapMigrator(quote, migrator_);
        emit GangSwapMigratorSetFor(quote, migrator_);
    }

    /// @dev The new version applies only to future creates in this quote.
    function _setGangSwapMigrator(address quote, address migrator_) private {
        if (
            migrator_ != address(0)
                && (_gangSwapCheck(migrator_, abi.encodeCall(IGangSwapMigratorCheck.launchpads, (address(this)))) != 1
                    || _gangSwapCheck(migrator_, abi.encodeCall(IGangSwapMigratorCheck.quote, ())) != uint160(quote)
                    || _gangSwapCheck(migrator_, abi.encodeCall(IGangSwapMigratorCheck.wired, ())) != 1)
        ) revert WrongGangSwapMigrator();
        Pad3GangSwapStore.Layout storage g = Pad3GangSwapStore.layout();
        if (quote == wbnb) {
            g.migrator = migrator_;
            emit GangSwapMigratorSet(migrator_);
        } else {
            g.quoteMigrator[quote] = migrator_;
            bool blocked = migrator_ == address(0);
            if (g.quoteBlocked[quote] != blocked) {
                g.quoteBlocked[quote] = blocked;
                emit GangSwapQuoteBlockedSet(quote, blocked);
            }
        }
    }

    /// @dev One word from a view of a candidate GangSwap migrator; anything else (a revert, no code, no return) refuses it.
    function _gangSwapCheck(address migrator_, bytes memory data) private view returns (uint256 word) {
        (bool ok, bytes memory ret) = migrator_.staticcall(data);
        if (!ok || ret.length < 32) revert WrongGangSwapMigrator();
        word = abi.decode(ret, (uint256));
    }

    /// @inheritdoc IGangSwapPad
    function setGangSwapDefaultMigrator(address migrator_) external onlyOwner {
        if (
            migrator_ != address(0)
                && (_gangSwapCheck(migrator_, abi.encodeCall(IGangSwapMigratorCheck.launchpads, (address(this)))) != 1
                    || _gangSwapCheck(migrator_, abi.encodeCall(IGangSwapMigratorCheck.quote, ())) != 0
                    || _gangSwapCheck(migrator_, abi.encodeCall(IGangSwapMigratorCheck.wired, ())) != 1)
        ) revert WrongGangSwapMigrator();
        Pad3GangSwapStore.layout().defaultMigrator = migrator_;
        emit GangSwapDefaultMigratorSet(migrator_);
    }

    /// @inheritdoc IGangSwapPad
    function gangSwapDefaultMigrator() external view returns (address) {
        return Pad3GangSwapStore.layout().defaultMigrator;
    }

    /// @inheritdoc IGangSwapPad
    function setGangSwapAnyQuote(bool allowAny, uint128 minDepthBnb) external onlyOwner {
        if (minDepthBnb != 0 && minDepthBnb < PadCommon.MIN_REF_DEPTH_BNB) revert BadGangSwapConfig();
        uint128 effective =
            minDepthBnb == 0 ? uint128(Pad3GangSwapStore.DEFAULT_ANY_QUOTE_MIN_DEPTH_BNB) : minDepthBnb;
        Pad3GangSwapStore.Layout storage g = Pad3GangSwapStore.layout();
        g.allowAnyQuote = allowAny;
        g.anyQuoteMinDepthBnb = effective;
        emit GangSwapAnyQuoteSet(allowAny, effective);
    }

    /// @inheritdoc IGangSwapPad
    function gangSwapAnyQuoteConfig() external view returns (bool allowAny, uint128 minDepthBnb) {
        Pad3GangSwapStore.Layout storage g = Pad3GangSwapStore.layout();
        return (g.allowAnyQuote, uint128(Pad3GangSwapStore.effectiveMinDepthBnb()));
    }

    /// @inheritdoc IGangSwapPad
    function setGangSwapQuoteBlocked(address quote, bool blocked) external onlyOwner {
        if (quote == address(0) || quote == wbnb) revert QuoteNotAllowed();
        Pad3GangSwapStore.layout().quoteBlocked[quote] = blocked;
        emit GangSwapQuoteBlockedSet(quote, blocked);
    }

    /// @inheritdoc IGangSwapPad
    function gangSwapQuoteBlocked(address quote) external view returns (bool) {
        return Pad3GangSwapStore.layout().quoteBlocked[quote];
    }

    /// @inheritdoc IGangSwapPad
    function gangSwapMigrator() external view returns (address) {
        return Pad3GangSwapStore.layout().migrator;
    }

    function gangSwapMigratorFor(address quote) external view returns (address) {
        return Pad3GangSwapStore.migratorFor(quote, wbnb, quoteRegistry);
    }

    /// @inheritdoc IGangSwapPad
    function gangSwapMigratorOf(address token) external view returns (address) {
        return Pad3GangSwapStore.migratorOf(token);
    }

    /// @inheritdoc IGangSwapPad
    function createGangSwap(
        string calldata name,
        string calldata symbol,
        string calldata logoURI,
        string calldata metaURI,
        uint256 gradBnb,
        address migrator_
    ) external nonReentrant returns (address token) {
        token = _createGangSwap(name, symbol, logoURI, metaURI, wbnb, address(0), gradBnb, migrator_);
    }

    /// @inheritdoc IGangSwapPad
    /// @dev `createGangSwap`, then `createWithGradReward`'s funding with no countdown module (an untaxed token has no tax
    ///      recipient). A kind-4 token takes no carry and no promoter share: refused here, never dropped silently.
    function createGangSwapWithGradReward(
        string calldata name,
        string calldata symbol,
        string calldata logoURI,
        string calldata metaURI,
        uint256 gradBnb,
        address migrator_,
        GradConfig calldata cfg
    ) external nonReentrant returns (address token) {
        Pad3GradStore.Layout storage g = Pad3GradStore.checkConfig(cfg);
        if (cfg.carryBps != 0 || cfg.promoteBps != 0 || cfg.promoteWindow != 0) revert BadGradConfig();
        token = _createGangSwap(name, symbol, logoURI, metaURI, wbnb, address(0), gradBnb, migrator_);
        Pad3GradStore.fund(g, token, wbnb, address(0), cfg);
    }

    /// @inheritdoc IGangSwapPad
    function createGangSwapQuoted(
        string calldata name,
        string calldata symbol,
        string calldata logoURI,
        string calldata metaURI,
        address quote,
        address refPool,
        uint256 gradBnb,
        address migrator_
    ) external nonReentrant returns (address token) {
        token = _createGangSwap(name, symbol, logoURI, metaURI, quote, refPool, gradBnb, migrator_);
    }

    /// @inheritdoc IGangSwapPad
    function createGangSwapQuotedWithGradReward(
        string calldata name,
        string calldata symbol,
        string calldata logoURI,
        string calldata metaURI,
        address quote,
        address refPool,
        uint256 gradBnb,
        address migrator_,
        GradConfig calldata cfg
    ) external nonReentrant returns (address token) {
        Pad3GradStore.Layout storage g = _checkGangSwapGradConfig(cfg);
        token = _createGangSwap(name, symbol, logoURI, metaURI, quote, refPool, gradBnb, migrator_);
        Pad3GradStore.fund(g, token, quote, address(0), cfg);
    }

    function _checkGangSwapGradConfig(GradConfig calldata cfg) private view returns (Pad3GradStore.Layout storage g) {
        g = Pad3GradStore.checkConfig(cfg);
        if (cfg.carryBps != 0 || cfg.promoteBps != 0 || cfg.promoteWindow != 0) revert BadGradConfig();
    }

    function _createGangSwap(
        string calldata name,
        string calldata symbol,
        string calldata logoURI,
        string calldata metaURI,
        address quote,
        address refPool,
        uint256 gradBnb,
        address migrator_
    ) private returns (address token) {
        address current = Pad3GangSwapStore.migratorFor(quote, wbnb, quoteRegistry);
        if (current == address(0)) revert GangSwapNotOpen();
        if (migrator_ != current) revert GangSwapVersionChanged(current);
        Deps memory d = Pad3VanityStore.creationDeps(_deps());
        if (quote == wbnb && refPool == address(0)) {
            token = CurveLogic3.createGangSwap(_config, curves, d, name, symbol, logoURI, metaURI, gradBnb, migrator_);
        } else {
            bool dedicated = quote != wbnb && Pad3GangSwapStore.layout().quoteMigrator[quote] != address(0);
            uint256 minDepthBnb = dedicated || !Pad3GangSwapStore.layout().allowAnyQuote
                || QuoteRegistry(quoteRegistry).isQuoted(quote)
                ? PadCommon.MIN_REF_DEPTH_BNB
                : Pad3GangSwapStore.effectiveMinDepthBnb();
            token = CurveLogic3.createGangSwapQuoted(
                _config,
                curves,
                bridgePoolOf,
                d,
                name,
                symbol,
                logoURI,
                metaURI,
                quote,
                refPool,
                gradBnb,
                migrator_,
                dedicated,
                minDepthBnb
            );
        }
        _recordCurve(token, logoURI, gradBnb, Pad3GangSwapStore.KIND);
        emit GangSwapCreated(token, migrator_);
    }

    function _recordCurve(address token, string calldata logoURI, uint256 gradBnb, uint8 kind) private {
        gradTargetOf[token] = gradBnb;
        kindOf[token] = kind;
        tokenVersionOf[token] = TOKEN_VERSION;
        emit TokenVersionSet(token, TOKEN_VERSION);
        logoURIOf[token] = logoURI;
        allTokens.push(token);
        uint40 openAt = Pad3AgentWindowStore.consume(curves[token].creator, token);
        if (openAt != 0) emit IGangAgentWindow.AgentWindowSet(token, openAt);
    }

    function _deps() internal view returns (Deps memory) {
        return Deps({
            quoteRegistry: quoteRegistry,
            dividendVault: dividendVault,
            platformBucket: platformBucket,
            taxHandler: taxHandler,
            tokenDeployer: tokenDeployer,
            wbnb: wbnb
        });
    }
}
