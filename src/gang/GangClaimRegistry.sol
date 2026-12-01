// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";

/// @title GangClaimRegistry — parameter table for GangClaimModule clones (attester, guardian, challenge window)
/// @notice Owned by the Safe multisig. Holds zero funds and has no fund-transfer authority:
///         - `attester`: off-chain verification signer that checks a claimant's public X / GitHub / Binance Square
///           proof post and signs an EIP-712 ClaimAttestation bound to a specific clone, claimant, proof URL hash and
///           nonce.
///         - `guardian`: watchtower allowed ONLY to reject an active CLAIM_REQUESTED during its public challenge
///           window (e.g., hijacked account or invalid/deleted proof post). Never redirects or withdraws funds.
///         - `challengeWindow`: public review period between `requestClaim` and `finalizeClaim` (default 6 hours;
///           bounded to [1 hour, 72 hours]).
/// @dev Not upgradeable. Clones read `attester()`, `guardian()` and `challengeWindow()` live so key rotation or
///      challenge-window adjustments take effect across existing clones without upgrading any clone.
contract GangClaimRegistry is Ownable2Step {
    uint64 public constant MIN_CHALLENGE_WINDOW = 1 hours;
    uint64 public constant MAX_CHALLENGE_WINDOW = 72 hours;
    uint64 public constant DEFAULT_CHALLENGE_WINDOW = 6 hours;

    address public attester;
    address public guardian;
    uint64 public challengeWindow;

    event AttesterSet(address indexed oldAttester, address indexed newAttester);
    event GuardianSet(address indexed oldGuardian, address indexed newGuardian);
    event ChallengeWindowSet(uint64 oldWindow, uint64 newWindow);

    error ZeroAddress();
    error BadChallengeWindow();

    constructor(address owner_, address attester_, address guardian_, uint64 challengeWindow_) Ownable(owner_) {
        if (attester_ == address(0) || guardian_ == address(0)) revert ZeroAddress();
        uint64 win = challengeWindow_ == 0 ? DEFAULT_CHALLENGE_WINDOW : challengeWindow_;
        if (win < MIN_CHALLENGE_WINDOW || win > MAX_CHALLENGE_WINDOW) revert BadChallengeWindow();
        attester = attester_;
        guardian = guardian_;
        challengeWindow = win;
        emit AttesterSet(address(0), attester_);
        emit GuardianSet(address(0), guardian_);
        emit ChallengeWindowSet(0, win);
    }

    function setAttester(address newAttester) external onlyOwner {
        if (newAttester == address(0)) revert ZeroAddress();
        emit AttesterSet(attester, newAttester);
        attester = newAttester;
    }

    function setGuardian(address newGuardian) external onlyOwner {
        if (newGuardian == address(0)) revert ZeroAddress();
        emit GuardianSet(guardian, newGuardian);
        guardian = newGuardian;
    }

    function setChallengeWindow(uint64 newWindow) external onlyOwner {
        if (newWindow < MIN_CHALLENGE_WINDOW || newWindow > MAX_CHALLENGE_WINDOW) revert BadChallengeWindow();
        emit ChallengeWindowSet(challengeWindow, newWindow);
        challengeWindow = newWindow;
    }
}
