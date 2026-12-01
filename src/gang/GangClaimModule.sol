// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IGangPadBondView, IBondPair, IBondToken} from "./GangBond.sol";
import {IGangPad} from "./interfaces/IGangPad.sol";
import {IGangPadHandler} from "./interfaces/IGangPadDeps.sol";
import {IGangRecipientModule} from "./interfaces/IGangRecipientModule.sol";
import {IQuoteRegistryView} from "./GangSplitModule.sol";

interface IGangClaimRegistryView {
    function attester() external view returns (address);
    function guardian() external view returns (address);
    function challengeWindow() external view returns (uint64);
}

interface IClaimWBNB {
    function deposit() external payable;
}

/// @title GangClaimModule (指名悬赏认领 · Claim-or-Burn)
/// @notice The tax recipient of one V3 (curve) token that locks its target bounty (80%–100% of incoming post-grad tax
///         plus 100% of any permissionless `fund` / `fundBnb` seed donations) for a named off-chain target (X handle,
///         GitHub repo, or Binance Square creator):
///         - Outcome A (Claim): before the deadline (even before graduation, for seed donations), ANY regular BSC
///           wallet (no Agent ID required) submits an EIP-712 ClaimAttestation signed by `registry.attester()` after
///           the target publishes a public proof post. After the public `challengeWindow` (default 6 hours, rejectable
///           by `registry.guardian()` if invalid/hijacked), `finalizeClaim()` pays out the accumulated bounty and
///           permanently routes future target-share taxes to `beneficiary`.
///         - Outcome B (Expire -> Burn): if unclaimed past `claimDeadline` (`gradAt + claimDuration`), or past
///           `UNGRAD_DEADLINE_DURATION` (30 days from `bind`) while still ungraduated, anyone calls `expire()` to
///           permanently switch into `BURNING`. On a graduated token, all accumulated bounty and future target-share
///           taxes are bought back from the PancakeSwap pair in TWAP-checked chunks (GangBuybackSplitter v4 math) and
///           sent to 0xdead. If ungraduated past 30 days, seed funds go directly to 0xdead (no platform custody); any
///           tax arriving if it ever graduates later still burns via `burnChunk`.
/// @dev Not upgradeable (EIP-1167 clone of a fixed implementation), no owner. Fixed `claimToken`, `claimQuote`,
///      `platform`, `targetIdHash`, `claimDuration` and `creatorBps` at clone time (K-13). Keeper compatibility:
///      `previewWork()` / `work()` automatically drives graduation sync, challenge-window finalization, expiry, and
///      chunked buyback-burn without any custom keeper code. docs/SPEC-CLAIM-OR-BURN-2026-12-01.md.
contract GangClaimModule is IGangRecipientModule, ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum ClaimState {
        PENDING,
        CLAIM_REQUESTED,
        CLAIMED,
        BURNING
    }

    uint256 public constant BPS = 10_000;
    /// @notice Maximum share of incoming post-grad tax the creator may take (20%); `fund` donations are always 100% bounty.
    uint16 public constant MAX_CREATOR_BPS = 2_000;
    uint64 public constant MIN_CLAIM_DURATION = 3 days;
    uint64 public constant MAX_CLAIM_DURATION = 30 days;
    /// @notice Fallback deadline if the token never graduates after `bind`.
    uint64 public constant UNGRAD_DEADLINE_DURATION = 30 days;

    uint8 public constant PLATFORM_X = 1;
    uint8 public constant PLATFORM_GITHUB = 2;
    uint8 public constant PLATFORM_BINANCE_SQUARE = 3;

    /// @notice GangBuybackSplitter v4 buy-back constants (identical math and keeper cadence).
    uint256 public constant CHUNK_MAX_BPS = 50;
    uint32 public constant TWAP_WINDOW = 10 minutes;
    uint64 public constant CHUNK_GAP = 4 minutes;
    uint256 public constant MAX_PRICE_RISE_BPS = 200;
    uint256 public constant DEX_FEE_NUM = 9975;
    uint256 public constant DEX_FEE_DEN = 10_000;
    uint256 public constant WORK_SLIPPAGE_BPS = 100;
    uint256 public constant WORK_MIN_BPS = 5;

    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;
    bytes32 public constant MODULE_TYPE = "claim-burn-v1";

    bytes32 public constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 public constant EIP712_NAME_HASH = keccak256("GangClaimModule");
    bytes32 public constant EIP712_VERSION_HASH = keccak256("1");
    bytes32 public constant CLAIM_TYPEHASH = keccak256(
        "ClaimAttestation(address module,uint8 platform,bytes32 targetIdHash,address claimant,bytes32 proofUrlHash,uint64 expiresAt,uint256 nonce)"
    );

    uint8 internal constant KIND_CURVE = 1;

    address public immutable pad;
    address public immutable taxHandler;
    address public immutable registry;
    address public immutable gangQuote;
    address public immutable wbnb;
    address internal immutable _quoteRegistry;
    /// @notice The factory that deployed the implementation: the only caller of a clone's `initialize`.
    address public immutable factory;
    address internal immutable _self;

    // ---------------------------------------------------------------- fixed at clone
    address public dev;
    address public payee;
    /// @notice The only token this clone can ever bind (CREATE2 abcd address, fixed at clone).
    address public claimToken;
    /// @notice The only quote this clone serves, fixed at clone.
    address public claimQuote;
    uint8 public platform;
    bytes32 public targetIdHash;
    uint64 public claimDuration;
    uint16 public creatorBps;

    // ---------------------------------------------------------------- runtime state
    address public token;
    address public quote;
    address public pair;
    bool internal _tokenIs0;

    uint64 public boundAt;
    uint64 public gradAt;
    uint64 public claimDeadline;

    ClaimState public state;
    address public pendingClaimant;
    bytes32 public pendingProofUrlHash;
    uint64 public claimUnlockAt;
    uint256 public claimNonce;

    address public beneficiary;
    bytes32 public claimedProofUrlHash;

    // ---------------------------------------------------------------- accounting
    uint256 public bountyHeld;
    uint256 public buybackLeft;
    uint256 public beneficiaryOwed;
    uint256 public devOwed;
    uint64 public lastBurnAt;

    struct Obs {
        uint256 cumulative;
        uint32 at;
    }

    struct Twap {
        Obs old;
        Obs recent;
    }

    Twap internal _twap;

    event Bound(address indexed token, address indexed quote, uint64 boundAt);
    event GraduationSynced(address indexed pair, uint64 gradAt, uint64 claimDeadline);
    event Funded(address indexed from, uint256 amount, uint256 bountyHeld);
    event Split(uint256 incoming, uint256 toTargetSide, uint256 toDev, ClaimState state);
    event DevOwed(uint256 amount);
    event DevReleased(uint256 amount);
    event BeneficiaryOwed(uint256 amount);
    event BeneficiaryReleased(uint256 amount);
    event Shortfall(uint256 amount);
    event PayeeSet(address indexed oldPayee, address indexed newPayee);
    event BeneficiarySet(address indexed oldBeneficiary, address indexed newBeneficiary);
    event ClaimRequested(address indexed claimant, bytes32 indexed proofUrlHash, uint64 unlockAt, uint256 nonce);
    event ClaimRejected(address indexed claimant, bytes32 indexed proofUrlHash, uint256 newNonce, string reason);
    event ClaimFinalized(address indexed beneficiary, bytes32 indexed proofUrlHash, uint256 paidAmount);
    event ExpiredToBurn(uint256 amount, bool graduated);
    event BoughtBack(uint256 quoteIn, uint256 burned, uint256 left);
    event Swept(address indexed asset, uint256 amount);

    error ZeroAddress();
    error ZeroAmount();
    error NotClone();
    error NotFactory();
    error AlreadyInitialized();
    error BadQuote();
    error BadPlatform();
    error BadTarget();
    error BadDuration();
    error BadBps();
    error BadPayee();
    error NotDev();
    error NotBeneficiary();
    error NotGuardian();
    error AlreadyBound();
    error NotBound();
    error WrongToken();
    error WrongQuote();
    error NotCurve();
    error NotCreator();
    error NotRecipient();
    error NotWbnbQuote();
    error NotFundable();
    error BadState();
    error BadClaimant();
    error BadProof();
    error SigExpired();
    error BadSignature();
    error ClaimDeadlinePassed();
    error ChallengeNotOver();
    error NotExpired();
    error NothingOwed();
    error NothingToBurn();
    error BurnTooSoon();
    error NotTradable();
    error Slippage();
    error NotSweepable();

    modifier onlyDev() {
        if (msg.sender != dev) revert NotDev();
        _;
    }

    modifier onlyBeneficiary() {
        if (msg.sender != beneficiary) revert NotBeneficiary();
        _;
    }

    /// @dev The implementation, deployed by the factory; it is never initialized itself.
    constructor(address pad_, address registry_, address gangQuote_) {
        if (pad_ == address(0) || registry_ == address(0)) revert ZeroAddress();
        pad = pad_;
        taxHandler = IGangPad(pad_).taxHandler();
        registry = registry_;
        gangQuote = gangQuote_;
        wbnb = IGangPad(pad_).wbnb();
        _quoteRegistry = IGangPad(pad_).quoteRegistry();
        factory = msg.sender;
        _self = address(this);
    }

    /// @notice Clone initialization by the factory in the deployment tx. All economic & target terms are immutable after.
    function initialize(
        address dev_,
        address token_,
        address claimQuote_,
        uint8 platform_,
        bytes32 targetIdHash_,
        uint64 claimDuration_,
        uint16 creatorBps_,
        address payee_
    ) external {
        if (address(this) == _self) revert NotClone();
        if (msg.sender != factory) revert NotFactory();
        if (dev != address(0)) revert AlreadyInitialized();
        if (dev_ == address(0) || token_ == address(0) || claimQuote_ == address(0)) revert ZeroAddress();
        if (!keeperServes(claimQuote_)) revert BadQuote();
        if (platform_ < PLATFORM_X || platform_ > PLATFORM_BINANCE_SQUARE) revert BadPlatform();
        if (targetIdHash_ == bytes32(0)) revert BadTarget();
        if (claimDuration_ < MIN_CLAIM_DURATION || claimDuration_ > MAX_CLAIM_DURATION) revert BadDuration();
        if (creatorBps_ > MAX_CREATOR_BPS) revert BadBps();
        address to = payee_ == address(0) ? dev_ : payee_;
        if (to == address(this)) revert BadPayee();

        dev = dev_;
        payee = to;
        claimToken = token_;
        claimQuote = claimQuote_;
        platform = platform_;
        targetIdHash = targetIdHash_;
        claimDuration = claimDuration_;
        creatorBps = creatorBps_;
        emit PayeeSet(address(0), to);
    }

    function moduleType() external pure returns (bytes32) {
        return MODULE_TYPE;
    }

    /// @notice Dynamic EIP-712 domain separator (safe across EIP-1167 clones and chain forks).
    function DOMAIN_SEPARATOR() public view returns (bytes32) {
        return keccak256(
            abi.encode(EIP712_DOMAIN_TYPEHASH, EIP712_NAME_HASH, EIP712_VERSION_HASH, block.chainid, address(this))
        );
    }

    // ---------------------------------------------------------------- setup & role updates
    /// @notice Bind the dev's V3 token (once, permissionless). Checks exact CREATE2 token, quote, creator & recipient.
    function bind(address token_) external {
        if (token != address(0)) revert AlreadyBound();
        if (token_ != claimToken) revert WrongToken();
        if (IGangPadBondView(pad).kindOf(token_) != KIND_CURVE) revert NotCurve();
        (address creator, address quote_,,,,,,,,,,) = IGangPadBondView(pad).curves(token_);
        if (creator != dev) revert NotCreator();
        if (quote_ != claimQuote) revert WrongQuote();
        (, address recipient) = IGangPadHandler(taxHandler).routeOf(token_);
        if (recipient != address(this)) revert NotRecipient();

        token = token_;
        quote = quote_;
        boundAt = uint64(block.timestamp);
        emit Bound(token_, quote_, uint64(block.timestamp));
        _syncGraduation();
    }

    /// @notice Observe graduation on the pad and start the post-graduation claim countdown once.
    function syncGraduation() external nonReentrant returns (bool graduated) {
        if (token == address(0)) revert NotBound();
        return _syncGraduation();
    }

    /// @notice Update dev's own payout address (creatorBps portion). Splits pending quote to old payee first.
    function setPayee(address newPayee) external onlyDev nonReentrant {
        if (newPayee == address(0)) revert ZeroAddress();
        if (newPayee == address(this)) revert BadPayee();
        _split();
        emit PayeeSet(payee, newPayee);
        payee = newPayee;
    }

    /// @notice Update finalized beneficiary's own payout address. Splits pending quote to old beneficiary first.
    function setBeneficiary(address newBeneficiary) external onlyBeneficiary nonReentrant {
        if (newBeneficiary == address(0)) revert ZeroAddress();
        if (newBeneficiary == address(this)) revert BadClaimant();
        _split();
        emit BeneficiarySet(beneficiary, newBeneficiary);
        beneficiary = newBeneficiary;
    }

    // ---------------------------------------------------------------- seed funding (100% to bounty)
    /// @notice Permissionless seed donation in the bound ERC-20 quote. 100% goes to `bountyHeld` (0% to creator).
    function fund(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        address q = quote;
        if (q == address(0)) revert NotBound();
        if (state != ClaimState.PENDING && state != ClaimState.CLAIM_REQUESTED) revert NotFundable();
        _syncGraduation();
        if (state == ClaimState.PENDING && _isDeadlinePassed()) revert ClaimDeadlinePassed();
        _split();
        uint256 before = IERC20(q).balanceOf(address(this));
        IERC20(q).safeTransferFrom(msg.sender, address(this), amount);
        uint256 received = IERC20(q).balanceOf(address(this)) - before;
        if (received == 0) revert ZeroAmount();
        bountyHeld += received;
        emit Funded(msg.sender, received, bountyHeld);
    }

    /// @notice Permissionless seed donation in native BNB (only when bound quote is WBNB). 100% goes to `bountyHeld`.
    function fundBnb() external payable nonReentrant {
        if (msg.value == 0) revert ZeroAmount();
        address q = quote;
        if (q == address(0)) revert NotBound();
        if (q != wbnb) revert NotWbnbQuote();
        if (state != ClaimState.PENDING && state != ClaimState.CLAIM_REQUESTED) revert NotFundable();
        _syncGraduation();
        if (state == ClaimState.PENDING && _isDeadlinePassed()) revert ClaimDeadlinePassed();
        _split();
        IClaimWBNB(wbnb).deposit{value: msg.value}();
        bountyHeld += msg.value;
        emit Funded(msg.sender, msg.value, bountyHeld);
    }

    // ---------------------------------------------------------------- claim flow (no Agent ID required)
    /// @notice Start a claim for `claimant` (any regular BSC address) using an attester-signed EIP-712 proof.
    ///         Allowed before graduation (for seed bounty) or after graduation before `claimDeadline`.
    function requestClaim(address claimant, bytes32 proofUrlHash, uint64 expiresAt, bytes calldata sig)
        external
        nonReentrant
    {
        if (token == address(0)) revert NotBound();
        if (state != ClaimState.PENDING) revert BadState();
        if (claimant == address(0) || claimant == address(this)) revert BadClaimant();
        if (proofUrlHash == bytes32(0)) revert BadProof();
        if (block.timestamp > expiresAt) revert SigExpired();

        _syncGraduation();
        if (_isDeadlinePassed()) revert ClaimDeadlinePassed();
        _split();

        uint256 nonce = claimNonce;
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                DOMAIN_SEPARATOR(),
                keccak256(
                    abi.encode(
                        CLAIM_TYPEHASH, address(this), platform, targetIdHash, claimant, proofUrlHash, expiresAt, nonce
                    )
                )
            )
        );
        address signer = ECDSA.recover(digest, sig);
        if (signer != IGangClaimRegistryView(registry).attester()) revert BadSignature();

        uint64 unlockAt = uint64(block.timestamp) + IGangClaimRegistryView(registry).challengeWindow();
        state = ClaimState.CLAIM_REQUESTED;
        pendingClaimant = claimant;
        pendingProofUrlHash = proofUrlHash;
        claimUnlockAt = unlockAt;

        emit ClaimRequested(claimant, proofUrlHash, unlockAt, nonce);
    }

    /// @notice Guardian-only: reject an active CLAIM_REQUESTED (e.g., hijacked account or deleted proof post).
    ///         Increments `claimNonce` so the old attestation cannot be replayed. Never moves funds.
    function rejectClaim(string calldata reason) external nonReentrant {
        if (msg.sender != IGangClaimRegistryView(registry).guardian()) revert NotGuardian();
        if (state != ClaimState.CLAIM_REQUESTED) revert BadState();

        address oldClaimant = pendingClaimant;
        bytes32 oldProof = pendingProofUrlHash;
        pendingClaimant = address(0);
        pendingProofUrlHash = bytes32(0);
        claimUnlockAt = 0;
        uint256 newNonce = ++claimNonce;
        state = ClaimState.PENDING;

        emit ClaimRejected(oldClaimant, oldProof, newNonce, reason);
    }

    /// @notice Permissionless (also called by keeper `work`): finalize claim once `challengeWindow` has elapsed.
    function finalizeClaim() external nonReentrant {
        _finalizeClaim();
    }

    // ---------------------------------------------------------------- expire -> burn flow
    /// @notice Permissionless (also called by keeper `work`): permanently switch to `BURNING` once unclaimed past deadline.
    function expire() external nonReentrant {
        _expire();
    }

    /// @notice Split incoming quote, then execute one TWAP-checked buyback-and-burn chunk (only in `BURNING` state).
    function burnChunk(uint256 minTokensOut) external nonReentrant returns (uint256 quoteIn, uint256 burned) {
        return _burnChunk(minTokensOut);
    }

    // ---------------------------------------------------------------- accounting & pull fallbacks
    function split() external nonReentrant {
        if (token == address(0)) revert NotBound();
        _syncGraduation();
        _split();
    }

    function releaseDev() external nonReentrant returns (uint256 amount) {
        if (token == address(0)) revert NotBound();
        _split();
        amount = devOwed;
        if (amount == 0) revert NothingOwed();
        devOwed = 0;
        IERC20(quote).safeTransfer(payee, amount);
        emit DevReleased(amount);
    }

    function releaseBeneficiary() external nonReentrant returns (uint256 amount) {
        if (token == address(0)) revert NotBound();
        _split();
        amount = beneficiaryOwed;
        if (amount == 0) revert NothingOwed();
        beneficiaryOwed = 0;
        IERC20(quote).safeTransfer(beneficiary, amount);
        emit BeneficiaryReleased(amount);
    }

    /// @notice Bound only: send any stray non-quote asset to 0xdead (as GangFloorModule).
    function sweep(address asset) external nonReentrant {
        if (quote == address(0)) revert NotBound();
        if (asset == quote) revert NotSweepable();
        uint256 amount = IERC20(asset).balanceOf(address(this));
        if (amount == 0) revert ZeroAmount();
        IERC20(asset).safeTransfer(DEAD, amount);
        emit Swept(asset, amount);
    }

    // ---------------------------------------------------------------- IGangRecipientModule keeper hooks
    /// @notice Keeper lifecycle driver:
    ///         1. Graduation detected on pad but not synced yet -> syncGraduation
    ///         2. CLAIM_REQUESTED past unlockAt -> finalizeClaim (auto-pays target)
    ///         3. PENDING past deadline -> expire (flips to BURNING)
    ///         4. BURNING -> TWAP observation or chunked buyback-burn (as GangBuybackSplitter)
    ///         5. PENDING / CLAIM_REQUESTED / CLAIMED with unsplit quote >= WORK_MIN_BPS of pair reserve -> split
    function previewWork() external view returns (bool due, uint256 minOut) {
        if (token == address(0)) return (false, 0);
        if (gradAt == 0 && _isPadGraduated()) return (true, 0);
        if (state == ClaimState.CLAIM_REQUESTED && block.timestamp >= claimUnlockAt) return (true, 0);
        if (state == ClaimState.PENDING && _isDeadlinePassed()) return (true, 0);
        if (state == ClaimState.BURNING) {
            (bool ready,, uint256 tokensOut, bool moves, bool small) = _previewBurn();
            if (small) return (false, 0);
            if (ready) return (true, (tokensOut * (BPS - WORK_SLIPPAGE_BPS)) / BPS);
            return (moves, 0);
        }
        if (pair != address(0)) {
            uint256 incoming = unsplit();
            if (incoming == 0) return (false, 0);
            (, uint256 rQ,) = _pairState(pair, _tokenIs0);
            if (incoming * BPS >= rQ * WORK_MIN_BPS) return (true, 0);
        }
        return (false, 0);
    }

    function work(uint256 minOut) external nonReentrant {
        if (token == address(0)) revert NotBound();
        if (gradAt == 0 && _isPadGraduated()) {
            _syncGraduation();
            _split();
            return;
        }
        if (state == ClaimState.CLAIM_REQUESTED && block.timestamp >= claimUnlockAt) {
            _finalizeClaim();
            return;
        }
        if (state == ClaimState.PENDING && _isDeadlinePassed()) {
            _expire();
            return;
        }
        if (state == ClaimState.BURNING) {
            _burnChunk(minOut);
            return;
        }
        _split();
    }

    // ---------------------------------------------------------------- views
    function keeperServes(address asset) public view returns (bool) {
        if (asset == wbnb) return true;
        if (gangQuote != address(0) && asset == gangQuote) return true;
        return IQuoteRegistryView(_quoteRegistry).isQuoted(asset);
    }

    function unsplit() public view returns (uint256) {
        if (quote == address(0)) return 0;
        uint256 bal = IERC20(quote).balanceOf(address(this));
        uint256 held = bountyHeld + buybackLeft + beneficiaryOwed + devOwed;
        return bal > held ? bal - held : 0;
    }

    /// @notice Effective deadline: 0 when unbound or terminal (`CLAIMED` / `BURNING`); `claimDeadline` once graduation
    ///         is synced; `now + claimDuration` if graduated on pad but not synced yet; else `boundAt + 30 days`.
    function effectiveDeadline() external view returns (uint64) {
        if (boundAt == 0) return 0;
        if (state == ClaimState.CLAIMED || state == ClaimState.BURNING) return 0;
        if (gradAt != 0) return claimDeadline;
        if (_isPadGraduated()) return uint64(block.timestamp) + claimDuration;
        return boundAt + UNGRAD_DEADLINE_DURATION;
    }

    function canExpire() external view returns (bool) {
        if (token == address(0) || state != ClaimState.PENDING) return false;
        if (gradAt == 0 && _isPadGraduated()) return false;
        return _isDeadlinePassed();
    }

    function previewBurn() external view returns (bool ready, uint256 quoteIn, uint256 tokensOut) {
        if (state != ClaimState.BURNING) return (false, 0, 0);
        (ready, quoteIn, tokensOut,,) = _previewBurn();
    }

    // ---------------------------------------------------------------- internal
    function _finalizeClaim() internal {
        if (token == address(0)) revert NotBound();
        if (state != ClaimState.CLAIM_REQUESTED) revert BadState();
        if (block.timestamp < claimUnlockAt) revert ChallengeNotOver();

        _syncGraduation();
        _split();

        address to = pendingClaimant;
        bytes32 proof = pendingProofUrlHash;
        uint256 payout = bountyHeld;

        bountyHeld = 0;
        pendingClaimant = address(0);
        pendingProofUrlHash = bytes32(0);
        claimUnlockAt = 0;
        claimDeadline = 0;
        claimNonce++;
        beneficiary = to;
        claimedProofUrlHash = proof;
        state = ClaimState.CLAIMED;

        if (payout != 0 && !_tryTransfer(quote, to, payout)) {
            beneficiaryOwed += payout;
            emit BeneficiaryOwed(payout);
        }
        emit ClaimFinalized(to, proof, payout);
    }

    function _expire() internal {
        if (token == address(0)) revert NotBound();
        if (state != ClaimState.PENDING) revert BadState();

        _syncGraduation();
        if (!_isDeadlinePassed()) revert NotExpired();
        _split();

        state = ClaimState.BURNING;
        uint256 amount = bountyHeld;
        bountyHeld = 0;

        bool isGrad = gradAt != 0;
        if (amount != 0) {
            if (isGrad) {
                buybackLeft += amount;
            } else if (!_tryTransfer(quote, DEAD, amount)) {
                // Quote refused DEAD transfer: retain for buyback if token ever graduates.
                buybackLeft += amount;
            }
        }
        emit ExpiredToBurn(amount, isGrad);
    }

    function _syncGraduation() internal returns (bool) {
        if (gradAt != 0) return true;
        (,,,,,, bool live,,,, address p,) = IGangPadBondView(pad).curves(token);
        if (!live) return false;
        gradAt = uint64(block.timestamp);
        uint64 deadline = (state == ClaimState.PENDING || state == ClaimState.CLAIM_REQUESTED)
            ? uint64(block.timestamp) + claimDuration
            : 0;
        claimDeadline = deadline;
        pair = p;
        _tokenIs0 = IBondPair(p).token0() == token;
        emit GraduationSynced(p, gradAt, deadline);
        return true;
    }

    function _isPadGraduated() internal view returns (bool live) {
        (,,,,,, live,,,,,) = IGangPadBondView(pad).curves(token);
    }

    function _isDeadlinePassed() internal view returns (bool) {
        if (gradAt != 0) return block.timestamp >= claimDeadline;
        return boundAt != 0 && block.timestamp >= boundAt + UNGRAD_DEADLINE_DURATION;
    }

    function _split() internal {
        if (quote == address(0)) return;
        uint256 bal = IERC20(quote).balanceOf(address(this));
        uint256 bHeld = bountyHeld;
        uint256 bBack = buybackLeft;
        uint256 benOwed = beneficiaryOwed;
        uint256 dOwed = devOwed;
        uint256 held = bHeld + bBack + benOwed + dOwed;

        if (bal < held) {
            uint256 newDev = (dOwed * bal) / held;
            uint256 newBen = (benOwed * bal) / held;
            uint256 newBounty = (bHeld * bal) / held;
            uint256 newBuyback = bal - newDev - newBen - newBounty;
            // If buybackLeft was 0, avoid shifting rounding dust into buybackLeft.
            if (bBack == 0 && newBuyback != 0) {
                if (bHeld != 0) newBounty += newBuyback;
                else if (benOwed != 0) newBen += newBuyback;
                else newDev += newBuyback;
                newBuyback = 0;
            }
            devOwed = newDev;
            beneficiaryOwed = newBen;
            bountyHeld = newBounty;
            buybackLeft = newBuyback;
            emit Shortfall(held - bal);
            return;
        }

        uint256 incoming = bal - held;
        if (incoming == 0) return;

        uint256 toDev = (incoming * creatorBps) / BPS;
        uint256 toTargetSide = incoming - toDev;

        if (toDev != 0 && !_tryTransfer(quote, payee, toDev)) {
            devOwed = dOwed + toDev;
            emit DevOwed(toDev);
        }

        ClaimState s = state;
        if (s == ClaimState.PENDING || s == ClaimState.CLAIM_REQUESTED) {
            bountyHeld = bHeld + toTargetSide;
        } else if (s == ClaimState.CLAIMED) {
            if (toTargetSide != 0 && !_tryTransfer(quote, beneficiary, toTargetSide)) {
                beneficiaryOwed = benOwed + toTargetSide;
                emit BeneficiaryOwed(toTargetSide);
            }
        } else {
            buybackLeft = bBack + toTargetSide;
        }
        emit Split(incoming, toTargetSide, toDev, s);
    }

    function _burnChunk(uint256 minTokensOut) internal returns (uint256 quoteIn, uint256 burned) {
        if (token == address(0)) revert NotBound();
        if (state != ClaimState.BURNING) revert BadState();
        _syncGraduation();
        _split();

        uint256 left = buybackLeft;
        if (left == 0) revert NothingToBurn();
        if (_tooSoon()) revert BurnTooSoon();
        address p = pair;
        if (p == address(0)) revert NotTradable();
        bool tokenIs0 = _tokenIs0;

        (uint256 rT, uint256 rQ, uint256 cum) = _pairState(p, tokenIs0);
        Twap memory w = _twap;
        uint32 seen = w.recent.at;
        (Twap memory next, bool ok) = _twapCheck(w, cum, rT, rQ);
        if (next.recent.at != seen) _twap = next;
        if (!ok) return (0, 0);

        quoteIn = _chunkOf(left, rQ);
        if (quoteIn == 0) return (0, 0);

        lastBurnAt = uint64(block.timestamp);
        left -= quoteIn;
        buybackLeft = left;
        IERC20(quote).safeTransfer(p, quoteIn);

        uint256 bal = IERC20(quote).balanceOf(p);
        uint256 got = bal > rQ ? bal - rQ : 0;
        uint256 out = _amountOut(got, rQ, rT);
        if (out != 0) {
            uint256 before = IERC20(token).balanceOf(address(this));
            if (tokenIs0) IBondPair(p).swap(out, 0, address(this), "");
            else IBondPair(p).swap(0, out, address(this), "");
            burned = IERC20(token).balanceOf(address(this)) - before;
            if (burned * quoteIn < minTokensOut * got) revert Slippage();
            IERC20(token).safeTransfer(DEAD, burned);
        }
        emit BoughtBack(quoteIn, burned, left);
    }

    function _previewBurn()
        internal
        view
        returns (bool ready, uint256 quoteIn, uint256 tokensOut, bool moves, bool small)
    {
        uint256 left = _buybackAfterSplit();
        if (left == 0 || _tooSoon()) return (false, 0, 0, false, true);
        address p = pair;
        bool tokenIs0 = _tokenIs0;
        if (p == address(0)) {
            bool live;
            (,,,,,, live,,,, p,) = IGangPadBondView(pad).curves(token);
            if (!live) return (false, 0, 0, false, true);
            tokenIs0 = IBondPair(p).token0() == token;
        }
        (uint256 rT, uint256 rQ, uint256 cum) = _pairState(p, tokenIs0);
        small = left * BPS < rQ * WORK_MIN_BPS;
        Twap memory w = _twap;
        uint32 seen = w.recent.at;
        Twap memory next;
        (next, ready) = _twapCheck(w, cum, rT, rQ);
        moves = next.recent.at != seen;
        if (!ready) return (false, 0, 0, moves, small);
        quoteIn = _chunkOf(left, rQ);
        if (quoteIn == 0) return (false, 0, 0, moves, small);
        uint256 out = _amountOut(quoteIn, rQ, rT);
        tokensOut = out - (out * IBondToken(token).buyTaxBps()) / BPS;
    }

    function _buybackAfterSplit() internal view returns (uint256) {
        if (quote == address(0)) return buybackLeft;
        uint256 bal = IERC20(quote).balanceOf(address(this));
        uint256 held = bountyHeld + buybackLeft + beneficiaryOwed + devOwed;
        if (bal < held) {
            uint256 newDev = (devOwed * bal) / held;
            uint256 newBen = (beneficiaryOwed * bal) / held;
            uint256 newBounty = (bountyHeld * bal) / held;
            return buybackLeft == 0 ? 0 : bal - newDev - newBen - newBounty;
        }
        uint256 incoming = bal - held;
        return buybackLeft + incoming - (incoming * creatorBps) / BPS;
    }

    function _tryTransfer(address asset, address to, uint256 amount) internal returns (bool) {
        (bool ok, bytes memory ret) = asset.call(abi.encodeCall(IERC20.transfer, (to, amount)));
        if (!ok) return false;
        if (ret.length == 0) return asset.code.length > 0;
        return ret.length >= 32 && abi.decode(ret, (bool));
    }

    function _tooSoon() internal view returns (bool) {
        uint64 last = lastBurnAt;
        return last != 0 && block.timestamp < last + CHUNK_GAP;
    }

    function _pairState(address p, bool tokenIs0) internal view returns (uint256 rT, uint256 rQ, uint256 cum) {
        (uint112 r0, uint112 r1, uint32 last) = IBondPair(p).getReserves();
        (rT, rQ) = tokenIs0 ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
        cum = tokenIs0 ? IBondPair(p).price0CumulativeLast() : IBondPair(p).price1CumulativeLast();
        uint32 now32 = uint32(block.timestamp);
        unchecked {
            if (last != now32 && rT != 0) cum += ((rQ << 112) / rT) * uint32(now32 - last);
        }
    }

    function _twapCheck(Twap memory w, uint256 cum, uint256 rT, uint256 rQ) internal view returns (Twap memory, bool) {
        uint32 now32 = uint32(block.timestamp);
        uint32 elapsed;
        uint256 avg;
        unchecked {
            if (w.recent.at == 0 || now32 - w.recent.at > 2 * TWAP_WINDOW) {
                w.recent = Obs(cum, now32);
                w.old = w.recent;
                return (w, false);
            }
            if (now32 - w.recent.at >= TWAP_WINDOW) {
                w.old = w.recent;
                w.recent = Obs(cum, now32);
            }
            elapsed = now32 - w.old.at;
            if (elapsed < TWAP_WINDOW || rT == 0 || rQ == 0) return (w, false);
            avg = (cum - w.old.cumulative) / elapsed;
        }
        uint256 spot = (rQ << 112) / rT;
        return (w, spot * BPS <= avg * (BPS + MAX_PRICE_RISE_BPS));
    }

    function _chunkOf(uint256 left, uint256 rQ) internal pure returns (uint256) {
        uint256 max = (rQ * CHUNK_MAX_BPS) / BPS;
        return left < max ? left : max;
    }

    function _amountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) internal pure returns (uint256) {
        if (reserveIn == 0 || reserveOut == 0) return 0;
        uint256 inWithFee = amountIn * DEX_FEE_NUM;
        return (inWithFee * reserveOut) / (reserveIn * DEX_FEE_DEN + inWithFee);
    }
}
