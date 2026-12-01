// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {GangLaunchpad3} from "../src/gang/GangLaunchpad3.sol";
import {Pad3Module} from "../src/gang/Pad3Module.sol";
import {Pad3VanityDeployer} from "../src/gang/Pad3VanityDeployer.sol";
import {GangClaimRegistry} from "../src/gang/GangClaimRegistry.sol";
import {GangClaimModule} from "../src/gang/GangClaimModule.sol";
import {GangClaimModuleFactory} from "../src/gang/GangClaimModuleFactory.sol";
import {IGangLaunchpad} from "../src/gang/interfaces/IGangLaunchpad.sol";
import {Pad3VanitySalt} from "./Pad3VanitySalt.sol";

/// @title ClaimBountyTestnetAcceptance — end-to-end BSC testnet (chain 97) acceptance of GangClaimModule (claim-burn-v1)
/// @notice Two-phase acceptance run (due to real wall-clock challengeWindow on testnet):
///         PHASE=1: mines an `0xabcd` token address, clones a 100% full-bounty GangClaimModule via CLAIM_FACTORY,
///                  creates the taxed V3 token via `createWithSalt`, binds the module, seeds 0.02 BNB via `fundBnb`,
///                  signs an EIP-712 ClaimAttestation with CLAIM_ATTESTER_PRIVATE_KEY, and calls `requestClaim` for a
///                  regular BSC claimant (no Agent ID required).
///         PHASE=2 (MODULE, CLAIMANT; run after `claimUnlockAt` has passed): calls permissionless `finalizeClaim()`,
///                  asserts `state == CLAIMED`, `beneficiary == CLAIMANT`, and exact WBNB payout received.
///         `--sig "report()"` prints module state (read-only).
/// @dev TESTNET ONLY (chainId == 97).
///      Env: DEPLOYER_PRIVATE_KEY, CLAIM_FACTORY, CLAIM_ATTESTER_PRIVATE_KEY, PHASE (1 or 2);
///      optional CLAIMANT (defaults to derived non-agent wallet); PHASE=2 also requires MODULE.
contract ClaimBountyTestnetAcceptance is Script {
    string internal constant NAME = "Claim Bounty Test";
    string internal constant SYMBOL = "CLMT";
    uint8 internal constant PLATFORM_GITHUB = 2;
    uint16 internal constant TAX_BPS = 300;
    uint64 internal constant CLAIM_DURATION = 3 days;
    uint256 internal constant SEED_BNB = 0.02 ether;

    error Check(string what);

    function run() external {
        require(block.chainid == 97, "testnet only");
        uint256 phase = vm.envUint("PHASE");
        if (phase == 1) _phase1();
        else if (phase == 2) _phase2();
        else revert Check("PHASE must be 1 or 2");
    }

    function _phase1() internal {
        uint256 devPk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        uint256 attesterPk = vm.envUint("CLAIM_ATTESTER_PRIVATE_KEY");
        address dev = vm.addr(devPk);
        address attester = vm.addr(attesterPk);

        GangClaimModuleFactory factory = GangClaimModuleFactory(vm.envAddress("CLAIM_FACTORY"));
        GangLaunchpad3 pad = GangLaunchpad3(payable(factory.pad()));
        GangClaimRegistry reg = GangClaimRegistry(factory.registry());
        if (reg.attester() != attester) revert Check("CLAIM_ATTESTER_PRIVATE_KEY does not match registry.attester()");
        if (!pad.isAgent(dev)) revert Check("deployer must hold an Agent ID");

        address vanity = Pad3Module(payable(address(pad))).vanityDeployer();
        if (vanity == address(0)) revert Check("vanityDeployer not enabled");

        address wbnb = pad.wbnb();
        address claimant = vm.envOr("CLAIMANT", vm.addr(uint256(keccak256(abi.encode(devPk, "claimant-testnet")))));
        bytes32 targetHash = keccak256("2:gangfun/acceptance-test");
        bytes32 modSalt = keccak256(abi.encode("claim-acceptance", block.number, block.timestamp));

        bytes32 initHash =
            Pad3VanityDeployer(vanity).tokenInitCodeHash(NAME, SYMBOL, "", pad.taxHandler(), TAX_BPS, TAX_BPS, false);
        (bytes32 tokSalt, address expectedToken) = Pad3VanitySalt.find(vanity, dev, initHash);

        uint256 seedBnb = vm.envOr("SEED_BNB", SEED_BNB);
        vm.startBroadcast(devPk);
        address modAddr =
            factory.create(expectedToken, wbnb, PLATFORM_GITHUB, targetHash, CLAIM_DURATION, 0, address(0), modSalt);
        IGangLaunchpad.TaxConfig memory tax =
            IGangLaunchpad.TaxConfig({buyTaxBps: TAX_BPS, sellTaxBps: TAX_BPS, dividendBps: 0, recipient: modAddr});
        bytes memory createCall =
            abi.encodeCall(GangLaunchpad3.createWithGradTarget, (NAME, SYMBOL, "", "", wbnb, address(0), tax, 6 ether));
        address tok = Pad3Module(payable(address(pad))).createWithSalt(tokSalt, createCall);
        GangClaimModule mod = GangClaimModule(modAddr);
        mod.bind(tok);
        mod.fundBnb{value: seedBnb}();

        bytes32 proofHash = keccak256(abi.encodePacked("https://gist.github.com/gangfun/acceptance-", block.timestamp));
        uint64 expiresAt = uint64(block.timestamp + 30 minutes);
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                mod.DOMAIN_SEPARATOR(),
                keccak256(
                    abi.encode(
                        mod.CLAIM_TYPEHASH(),
                        modAddr,
                        PLATFORM_GITHUB,
                        targetHash,
                        claimant,
                        proofHash,
                        expiresAt,
                        mod.claimNonce()
                    )
                )
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(attesterPk, digest);
        mod.requestClaim(claimant, proofHash, expiresAt, abi.encodePacked(r, s, v));
        vm.stopBroadcast();

        if (tok != expectedToken) revert Check("token address mismatch");
        if (mod.bountyHeld() != seedBnb) revert Check("bountyHeld != seedBnb");
        if (uint8(mod.state()) != uint8(GangClaimModule.ClaimState.CLAIM_REQUESTED)) {
            revert Check("state != CLAIM_REQUESTED");
        }

        console.log("MODULE       ", modAddr);
        console.log("TOKEN        ", tok);
        console.log("CLAIMANT     ", claimant);
        console.log("UNLOCK_AT    ", mod.claimUnlockAt());
        console.log("ok: phase 1 (module cloned, bound, seeded 0.02 BNB, EIP-712 claim requested)");
    }

    function _phase2() internal {
        uint256 pk = vm.envUint("DEPLOYER_PRIVATE_KEY");
        GangClaimModule mod = GangClaimModule(vm.envAddress("MODULE"));
        if (uint8(mod.state()) != uint8(GangClaimModule.ClaimState.CLAIM_REQUESTED)) {
            revert Check("expected CLAIM_REQUESTED");
        }
        if (block.timestamp < mod.claimUnlockAt()) revert Check("challengeWindow still active; wait until UNLOCK_AT");

        address claimant = mod.pendingClaimant();
        IERC20 quote = IERC20(mod.quote());
        uint256 beforeBal = quote.balanceOf(claimant);
        uint256 expectedPay = mod.bountyHeld();

        vm.startBroadcast(pk);
        mod.finalizeClaim();
        vm.stopBroadcast();

        if (uint8(mod.state()) != uint8(GangClaimModule.ClaimState.CLAIMED)) revert Check("state != CLAIMED");
        if (mod.beneficiary() != claimant) revert Check("beneficiary mismatch");
        if (mod.claimDeadline() != 0) revert Check("claimDeadline should be 0");
        if (quote.balanceOf(claimant) - beforeBal != expectedPay) revert Check("claimant payout mismatch");

        console.log("BENEFICIARY  ", claimant);
        console.log("PAID_WBNB    ", expectedPay);
        console.log("ok: phase 2 (claim finalized, full bounty paid to ordinary BSC wallet)");
    }

    function report() external view {
        GangClaimModule mod = GangClaimModule(vm.envAddress("MODULE"));
        console.log("module           ", address(mod));
        console.log("token            ", mod.token());
        console.log("quote            ", mod.quote());
        console.log("state            ", uint8(mod.state()));
        console.log("bountyHeld       ", mod.bountyHeld());
        console.log("buybackLeft      ", mod.buybackLeft());
        console.log("effectiveDeadline", mod.effectiveDeadline());
        console.log("claimUnlockAt    ", mod.claimUnlockAt());
        console.log("beneficiary      ", mod.beneficiary());
    }
}
