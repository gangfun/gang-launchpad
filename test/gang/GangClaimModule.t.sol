// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {GangFixture} from "../utils/GangFixture.sol";
import {TwapMockPairFactory} from "../mocks/TwapMockPair.sol";
import {GangClaimRegistry} from "../../src/gang/GangClaimRegistry.sol";
import {GangClaimModule} from "../../src/gang/GangClaimModule.sol";
import {GangClaimModuleFactory} from "../../src/gang/GangClaimModuleFactory.sol";
import {GangHandlerAdmin} from "../../src/gang/GangHandlerAdmin.sol";
import {GangLaunchpad} from "../../src/gang/GangLaunchpad.sol";
import {Pad3Module} from "../../src/gang/Pad3Module.sol";
import {Pad3VanityDeployer} from "../../src/gang/Pad3VanityDeployer.sol";
import {IGangLaunchpad} from "../../src/gang/interfaces/IGangLaunchpad.sol";
import {DeployGangClaimModuleFactory} from "../../script/DeployGangClaimModuleFactory.s.sol";

/// @dev Mock ERC20 with controllable transfer blacklist & burnable shortfall for edge-case tests.
contract ClaimMockERC20 is IERC20 {
    string public name = "MockQuote";
    string public symbol = "MQ";
    uint8 public decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => bool) public blocked;

    function mint(address to, uint256 amt) external {
        balanceOf[to] += amt;
        totalSupply += amt;
        emit Transfer(address(0), to, amt);
    }

    function seize(address from, uint256 amt) external {
        balanceOf[from] -= amt;
        totalSupply -= amt;
        emit Transfer(from, address(0), amt);
    }

    function setBlocked(address who, bool b) external {
        blocked[who] = b;
    }

    function approve(address s, uint256 amt) external returns (bool) {
        allowance[msg.sender][s] = amt;
        emit Approval(msg.sender, s, amt);
        return true;
    }

    function transfer(address to, uint256 amt) external returns (bool) {
        if (blocked[to]) return false;
        balanceOf[msg.sender] -= amt;
        balanceOf[to] += amt;
        emit Transfer(msg.sender, to, amt);
        return true;
    }

    function transferFrom(address from, address to, uint256 amt) external returns (bool) {
        if (blocked[to]) return false;
        uint256 a = allowance[from][msg.sender];
        if (a != type(uint256).max) allowance[from][msg.sender] = a - amt;
        balanceOf[from] -= amt;
        balanceOf[to] += amt;
        emit Transfer(from, to, amt);
        return true;
    }
}

abstract contract ClaimBase is GangFixture {
    address keeper = makeAddr("keeper");
    address guardian = makeAddr("guardian");
    uint256 attesterPk = 0xA11E57;
    address attester;
    address alice;
    address bob;
    address kolWallet = makeAddr("kol_no_agent_id");
    address kolNewWallet = makeAddr("kol_new_wallet");
    address stranger = makeAddr("stranger");

    GangHandlerAdmin admin;
    GangClaimRegistry registry;
    GangClaimModuleFactory factory;
    Pad3VanityDeployer vanity;

    uint256 _salt;
    uint256 _names;
    string _planName;
    bytes32 _planSalt;
    address _planDev;

    string constant CREATE_SIG = "create(string,string,string,string,address,address,(uint16,uint16,uint16,address))";
    uint16 constant TAX = 300;
    uint64 constant CLAIM_DAYS = 7 days;
    address constant GANG = address(0x6A46);
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    bytes32 constant TARGET_GITHUB = keccak256("2:openclaw/openclaw");
    bytes32 constant PROOF_HASH = keccak256("https://gist.github.com/author/proof-1");

    function _newPad() internal virtual override returns (GangLaunchpad) {
        return _newPad3();
    }

    function _newPairFactory() internal virtual override returns (address) {
        return address(new TwapMockPairFactory());
    }

    function _deployClaim() internal {
        attester = vm.addr(attesterPk);
        _deployGang(keeper);
        alice = _newAgent();
        bob = _newAgent();

        vanity = new Pad3VanityDeployer(address(pad), address(tokenDeployer), address(flyDeployer));
        vm.prank(owner);
        Pad3Module(payable(address(pad))).enableVanity(address(vanity));

        admin = new GangHandlerAdmin(owner, address(handler));
        vm.startPrank(owner);
        handler.transferOwnership(address(admin));
        admin.exec(abi.encodeCall(Ownable2Step.acceptOwnership, ()));
        vm.stopPrank();

        registry = new GangClaimRegistry(owner, attester, guardian, 0); // defaults to 6 hours
        factory = new GangClaimModuleFactory(address(pad), address(admin), address(registry), GANG);
        vm.prank(owner);
        admin.setFactory(address(factory), true);
    }

    function _mine(bytes32 initHash, address dev) internal view returns (bytes32 salt, address predicted) {
        address deployer = address(vanity);
        bytes memory buffer = new bytes(85);
        for (uint256 i;; i++) {
            uint256 hash;
            assembly ("memory-safe") {
                let ptr := add(buffer, 32)
                mstore(ptr, dev)
                mstore(add(ptr, 32), i)
                let effectiveSalt := keccak256(ptr, 64)
                mstore(ptr, shl(248, 0xff))
                mstore(add(ptr, 1), shl(96, deployer))
                mstore(add(ptr, 21), effectiveSalt)
                mstore(add(ptr, 53), initHash)
                hash := keccak256(ptr, 85)
            }
            if (uint16(hash) == 0xabcd) return (bytes32(i), address(uint160(hash)));
        }
    }

    function _nextToken(address dev) internal returns (address predicted) {
        _planName = string.concat("Claim", vm.toString(++_names));
        bytes32 h = vanity.tokenInitCodeHash(_planName, "CLM", "meta", address(handler), TAX, TAX, false);
        (_planSalt, predicted) = _mine(h, dev);
        _planDev = dev;
    }

    function _createT(address creator, address quote, IGangLaunchpad.TaxConfig memory tax)
        internal
        returns (address t)
    {
        if (_planDev != creator) _nextToken(creator);
        bytes memory data =
            abi.encodeWithSignature(CREATE_SIG, _planName, "CLM", "logo", "meta", quote, address(0), tax);
        delete _planDev;
        vm.prank(creator);
        t = Pad3Module(payable(address(pad))).createWithSalt(_planSalt, data);
    }

    function _cloneClaim(
        address dev,
        address tok,
        address q,
        uint8 plat,
        bytes32 targetHash,
        uint64 dur,
        uint16 cBps,
        address pay
    ) internal returns (GangClaimModule m) {
        vm.prank(dev);
        m = GangClaimModule(factory.create(tok, q, plat, targetHash, dur, cBps, pay, bytes32(++_salt)));
    }

    function _launchBound(uint16 cBps, address pay) internal returns (address tok, GangClaimModule m) {
        address predicted = _nextToken(alice);
        m = _cloneClaim(alice, predicted, address(wbnb), 2, TARGET_GITHUB, CLAIM_DAYS, cBps, pay);
        IGangLaunchpad.TaxConfig memory tax =
            IGangLaunchpad.TaxConfig({buyTaxBps: TAX, sellTaxBps: TAX, dividendBps: 0, recipient: address(m)});
        tok = _createT(alice, address(wbnb), tax);
        assertEq(tok, predicted);
        m.bind(tok);
    }

    function _signClaim(
        GangClaimModule m,
        uint256 pk,
        address claimant,
        bytes32 proofHash,
        uint64 expiresAt,
        uint256 nonce
    ) internal view returns (bytes memory sig) {
        bytes32 structHash = keccak256(
            abi.encode(
                m.CLAIM_TYPEHASH(), address(m), m.platform(), m.targetIdHash(), claimant, proofHash, expiresAt, nonce
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", m.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        sig = abi.encodePacked(r, s, v);
    }
}

contract GangClaimModuleTest is ClaimBase {
    function setUp() public {
        _deployClaim();
    }

    // ---------------------------------------------------------------- Registry & deploy check
    function test_registry_defaults_governance_and_deploy_wiring() public {
        assertEq(registry.owner(), owner);
        assertEq(registry.attester(), attester);
        assertEq(registry.guardian(), guardian);
        assertEq(registry.challengeWindow(), 6 hours);

        DeployGangClaimModuleFactory script = new DeployGangClaimModuleFactory();
        script.check(address(pad), address(admin), address(registry), address(factory));
        script.checkCode(address(factory));
        assertEq(script.pendingBatch(address(admin), address(factory)).length, 0);

        vm.expectRevert();
        vm.prank(stranger);
        registry.setAttester(stranger);

        vm.startPrank(owner);
        vm.expectRevert(GangClaimRegistry.BadChallengeWindow.selector);
        registry.setChallengeWindow(59 minutes);

        vm.expectRevert(GangClaimRegistry.BadChallengeWindow.selector);
        registry.setChallengeWindow(73 hours);

        registry.setChallengeWindow(12 hours);
        assertEq(registry.challengeWindow(), 12 hours);

        registry.setAttester(bob);
        registry.setGuardian(alice);
        assertEq(registry.attester(), bob);
        assertEq(registry.guardian(), alice);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- Factory & Init bounds
    function test_factory_checks_and_clone_immutables() public {
        address predicted = _nextToken(alice);
        bytes32 salt = bytes32(uint256(42));
        address expectedModule = factory.predict(alice, salt);

        // Non-agent cannot create
        vm.prank(kolWallet);
        vm.expectRevert(GangClaimModuleFactory.NotAgent.selector);
        factory.create(predicted, address(wbnb), 2, TARGET_GITHUB, CLAIM_DAYS, 0, address(0), salt);

        // Bad token (not ending in abcd)
        vm.prank(alice);
        vm.expectRevert(GangClaimModuleFactory.BadToken.selector);
        factory.create(address(0x1234), address(wbnb), 2, TARGET_GITHUB, CLAIM_DAYS, 0, address(0), salt);

        // creatorBps > 2000 rejected
        vm.prank(alice);
        vm.expectRevert(GangClaimModule.BadBps.selector);
        factory.create(predicted, address(wbnb), 2, TARGET_GITHUB, CLAIM_DAYS, 2001, address(0), salt);

        // Invalid platform
        vm.prank(alice);
        vm.expectRevert(GangClaimModule.BadPlatform.selector);
        factory.create(predicted, address(wbnb), 4, TARGET_GITHUB, CLAIM_DAYS, 0, address(0), salt);

        // Invalid duration
        vm.prank(alice);
        vm.expectRevert(GangClaimModule.BadDuration.selector);
        factory.create(predicted, address(wbnb), 2, TARGET_GITHUB, 2 days, 0, address(0), salt);

        // Success
        vm.prank(alice);
        address mod = factory.create(predicted, address(wbnb), 2, TARGET_GITHUB, CLAIM_DAYS, 1500, address(0), salt);
        assertEq(mod, expectedModule);
        assertEq(factory.count(), 1);
        assertEq(admin.moduleOf(mod), address(factory));

        GangClaimModule m = GangClaimModule(mod);
        assertEq(m.moduleType(), bytes32("claim-burn-v1"));
        assertEq(m.dev(), alice);
        assertEq(m.payee(), alice);
        assertEq(m.creatorBps(), 1500);
        assertEq(m.platform(), 2);
        assertEq(m.targetIdHash(), TARGET_GITHUB);
    }

    // ---------------------------------------------------------------- Seed Funding (100% bounty)
    function test_fund_and_fundBnb_go_100pct_to_bounty_even_with_creatorBps() public {
        (, GangClaimModule m) = _launchBound(2000, address(0)); // 20% creatorBps
        uint256 aliceWbnbBefore = wbnb.balanceOf(alice);

        // Seed via native BNB (no Agent ID required)
        vm.deal(stranger, 2 ether);
        vm.prank(stranger);
        m.fundBnb{value: 1 ether}();
        assertEq(m.bountyHeld(), 1 ether);
        assertEq(wbnb.balanceOf(alice), aliceWbnbBefore); // 0% to creator!

        // Seed via WBNB ERC20
        wbnb.mintUnlimited(stranger, 1 ether);
        vm.startPrank(stranger);
        wbnb.approve(address(m), 0.5 ether);
        m.fund(0.5 ether);
        vm.stopPrank();
        assertEq(m.bountyHeld(), 1.5 ether);
        assertEq(wbnb.balanceOf(alice), aliceWbnbBefore);
    }

    // ---------------------------------------------------------------- Early Claim BEFORE Graduation (no Agent ID!)
    function test_early_claim_before_graduation_ordinary_wallet_and_subsequent_taxes() public {
        (address tok, GangClaimModule m) = _launchBound(1000, address(0)); // 10% dev, 90% beneficiary
        assertFalse(pad.isAgent(kolWallet)); // ordinary BSC wallet without Agent ID

        // Seed 2 BNB before graduation
        vm.deal(stranger, 2 ether);
        vm.prank(stranger);
        m.fundBnb{value: 2 ether}();

        // KOL requests claim with attester signature
        uint64 exp = uint64(block.timestamp + 1 hours);
        bytes memory sig = _signClaim(m, attesterPk, kolWallet, PROOF_HASH, exp, 0);
        vm.prank(kolWallet);
        m.requestClaim(kolWallet, PROOF_HASH, exp, sig);

        assertEq(uint8(m.state()), uint8(GangClaimModule.ClaimState.CLAIM_REQUESTED));
        assertEq(m.pendingClaimant(), kolWallet);
        assertEq(m.claimUnlockAt(), block.timestamp + 6 hours);

        // Cannot finalize early
        vm.warp(block.timestamp + 6 hours - 1);
        vm.expectRevert(GangClaimModule.ChallengeNotOver.selector);
        m.finalizeClaim();

        // At 6 hours, keeper automatically sees work due and finalizes!
        vm.warp(block.timestamp + 1);
        (bool due, uint256 minOut) = m.previewWork();
        assertTrue(due);
        assertEq(minOut, 0);
        vm.prank(keeper);
        m.work(0);

        assertEq(uint8(m.state()), uint8(GangClaimModule.ClaimState.CLAIMED));
        assertEq(m.beneficiary(), kolWallet);
        assertEq(m.claimedProofUrlHash(), PROOF_HASH);
        assertEq(wbnb.balanceOf(kolWallet), 2 ether);
        assertEq(m.bountyHeld(), 0);

        // Later the token graduates and generates post-grad tax -> 90% to kolWallet, 10% to alice!
        _graduate(tok);
        wbnb.mintUnlimited(address(m), 1 ether); // simulate tax arrival
        uint256 aliceBefore = wbnb.balanceOf(alice);
        uint256 kolBefore = wbnb.balanceOf(kolWallet);
        vm.prank(keeper);
        m.work(0); // syncs graduation & splits
        assertEq(m.claimDeadline(), 0); // already CLAIMED -> no bogus future claimDeadline
        assertEq(m.effectiveDeadline(), 0);
        assertEq(wbnb.balanceOf(alice) - aliceBefore, 0.1 ether);
        assertEq(wbnb.balanceOf(kolWallet) - kolBefore, 0.9 ether);

        // Beneficiary can change their own payout wallet
        vm.prank(kolWallet);
        m.setBeneficiary(kolNewWallet);
        assertEq(m.beneficiary(), kolNewWallet);

        wbnb.mintUnlimited(address(m), 1 ether);
        m.split();
        assertEq(wbnb.balanceOf(kolNewWallet), 0.9 ether);
    }

    // ---------------------------------------------------------------- Challenge Window & Guardian Reject
    function test_guardian_reject_invalidates_nonce_and_blocks_replay() public {
        (, GangClaimModule m) = _launchBound(0, address(0));
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        m.fundBnb{value: 1 ether}();

        uint64 exp = uint64(block.timestamp + 1 days);
        bytes memory sig0 = _signClaim(m, attesterPk, stranger, PROOF_HASH, exp, 0);
        vm.prank(stranger);
        m.requestClaim(stranger, PROOF_HASH, exp, sig0);

        // Non-guardian cannot reject
        vm.prank(alice);
        vm.expectRevert(GangClaimModule.NotGuardian.selector);
        m.rejectClaim("nope");

        // Guardian rejects hijacked claim
        vm.prank(guardian);
        m.rejectClaim("deleted proof post");

        assertEq(uint8(m.state()), uint8(GangClaimModule.ClaimState.PENDING));
        assertEq(m.claimNonce(), 1);
        assertEq(m.pendingClaimant(), address(0));

        // Old signature with nonce 0 cannot be replayed
        vm.prank(stranger);
        vm.expectRevert(GangClaimModule.BadSignature.selector);
        m.requestClaim(stranger, PROOF_HASH, exp, sig0);

        // Real KOL succeeds with nonce 1
        bytes memory sig1 = _signClaim(m, attesterPk, kolWallet, PROOF_HASH, exp, 1);
        vm.prank(kolWallet);
        m.requestClaim(kolWallet, PROOF_HASH, exp, sig1);
        vm.warp(block.timestamp + 6 hours);
        m.finalizeClaim();
        assertEq(wbnb.balanceOf(kolWallet), 1 ether);
    }

    // ---------------------------------------------------------------- Signature Validation Edge Cases
    function test_claim_signature_checks() public {
        (, GangClaimModule m) = _launchBound(0, address(0));
        uint64 exp = uint64(block.timestamp + 1 hours);

        // Wrong signer
        bytes memory badSig = _signClaim(m, 0xBAD516, kolWallet, PROOF_HASH, exp, 0);
        vm.expectRevert(GangClaimModule.BadSignature.selector);
        m.requestClaim(kolWallet, PROOF_HASH, exp, badSig);

        // Expired signature
        bytes memory goodSig = _signClaim(m, attesterPk, kolWallet, PROOF_HASH, exp, 0);
        vm.warp(exp + 1);
        vm.expectRevert(GangClaimModule.SigExpired.selector);
        m.requestClaim(kolWallet, PROOF_HASH, exp, goodSig);

        // Zero / self claimant rejected
        vm.expectRevert(GangClaimModule.BadClaimant.selector);
        m.requestClaim(address(0), PROOF_HASH, uint64(block.timestamp + 1 hours), goodSig);

        vm.expectRevert(GangClaimModule.BadClaimant.selector);
        m.requestClaim(address(m), PROOF_HASH, uint64(block.timestamp + 1 hours), goodSig);
    }

    // ---------------------------------------------------------------- Outcome B: Expire after graduation -> TWAP Burn
    function test_expire_after_graduation_burns_in_twap_chunks() public {
        (address tok, GangClaimModule m) = _launchBound(0, address(0)); // 0% dev, 100% bounty
        _graduate(tok);

        // Keeper observes graduation & starts 7-day countdown
        (bool due,) = m.previewWork();
        assertTrue(due);
        vm.prank(keeper);
        m.work(0);
        assertTrue(m.gradAt() > 0);
        assertEq(m.claimDeadline(), m.gradAt() + CLAIM_DAYS);

        // Simulate 2 BNB tax accumulated in bounty
        wbnb.mintUnlimited(address(m), 2 ether);
        m.split();
        assertEq(m.bountyHeld(), 2 ether);

        // Cannot expire before deadline
        vm.warp(m.claimDeadline() - 1);
        assertFalse(m.canExpire());
        vm.expectRevert(GangClaimModule.NotExpired.selector);
        m.expire();

        // At deadline, keeper flips PENDING -> BURNING
        vm.warp(m.claimDeadline());
        assertTrue(m.canExpire());
        (due,) = m.previewWork();
        assertTrue(due);
        vm.prank(keeper);
        m.work(0);

        assertEq(uint8(m.state()), uint8(GangClaimModule.ClaimState.BURNING));
        assertEq(m.bountyHeld(), 0);
        assertEq(m.buybackLeft(), 2 ether);

        // Seed funds rejected once BURNING
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        vm.expectRevert(GangClaimModule.NotFundable.selector);
        m.fundBnb{value: 0.1 ether}();

        // First work() records TWAP observation (no buy yet)
        (due,) = m.previewWork();
        assertTrue(due);
        uint256 deadBefore = IERC20(tok).balanceOf(DEAD);
        vm.prank(keeper);
        m.work(0);
        assertEq(IERC20(tok).balanceOf(DEAD), deadBefore);

        // Advance 10 minutes -> TWAP ready -> keeper buys & burns chunk!
        vm.warp(block.timestamp + 10 minutes);
        (bool ready, uint256 qIn, uint256 tOut) = m.previewBurn();
        assertTrue(ready);
        assertGt(qIn, 0);
        assertGt(tOut, 0);

        (bool workDue, uint256 minOut) = m.previewWork();
        assertTrue(workDue);
        assertGt(minOut, 0);

        vm.prank(keeper);
        m.work(minOut);
        uint256 deadAfter1 = IERC20(tok).balanceOf(DEAD);
        assertGt(deadAfter1, deadBefore);
        assertEq(m.buybackLeft(), 2 ether - qIn);

        // Immediate second burnChunk reverts BurnTooSoon
        vm.expectRevert(GangClaimModule.BurnTooSoon.selector);
        m.burnChunk(0);

        // After 4 minutes, next chunk burns cleanly
        vm.warp(block.timestamp + 4 minutes);
        (uint256 qIn2, uint256 burned2) = m.burnChunk(0);
        assertGt(qIn2, 0);
        assertGt(burned2, 0);
        assertEq(IERC20(tok).balanceOf(DEAD), deadAfter1 + burned2);

        // New post-expiry taxes also roll straight into buybackLeft
        wbnb.mintUnlimited(address(m), 0.5 ether);
        uint256 leftBefore = m.buybackLeft();
        m.split();
        assertEq(m.buybackLeft(), leftBefore + 0.5 ether);
    }

    // ---------------------------------------------------------------- Outcome B2: Expire BEFORE graduation (30d)
    function test_expire_ungraduated_after_30_days_sends_seed_to_dead() public {
        (address tok, GangClaimModule m) = _launchBound(0, address(0));
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        m.fundBnb{value: 1 ether}();

        // Still before 30 days -> cannot expire
        vm.warp(m.boundAt() + 30 days - 1);
        vm.expectRevert(GangClaimModule.NotExpired.selector);
        m.expire();

        // At 30 days -> seed goes to DEAD, state flips to BURNING
        vm.warp(m.boundAt() + 30 days);
        uint256 deadWbnbBefore = wbnb.balanceOf(DEAD);
        m.expire();
        assertEq(uint8(m.state()), uint8(GangClaimModule.ClaimState.BURNING));
        assertEq(m.bountyHeld(), 0);
        assertEq(wbnb.balanceOf(DEAD) - deadWbnbBefore, 1 ether);

        // If the token ever graduates later, subsequent taxes burn via burnChunk!
        _graduate(tok);
        wbnb.mintUnlimited(address(m), 0.5 ether);
        vm.prank(keeper);
        m.work(0); // syncs graduation & splits into buybackLeft
        assertEq(m.buybackLeft(), 0.5 ether);
    }

    // ---------------------------------------------------------------- Pull fallback (blacklisted recipient) & Shortfall
    function test_owed_pull_fallback_and_shortfall_and_sweep() public {
        ClaimMockERC20 mockQ = new ClaimMockERC20();
        vm.prank(owner);
        quoteRegistry.setQuote(address(mockQ), true, 15 ether);

        address predicted = _nextToken(alice);
        GangClaimModule m = _cloneClaim(alice, predicted, address(mockQ), 1, TARGET_GITHUB, CLAIM_DAYS, 2000, alice);
        IGangLaunchpad.TaxConfig memory tax =
            IGangLaunchpad.TaxConfig({buyTaxBps: TAX, sellTaxBps: TAX, dividendBps: 0, recipient: address(m)});
        address tok = _createT(alice, address(mockQ), tax);
        m.bind(tok);

        // Block both alice and kolWallet on mockQ
        mockQ.setBlocked(alice, true);
        mockQ.setBlocked(kolWallet, true);

        // Incoming tax -> dev part becomes devOwed, 80% enters bountyHeld
        mockQ.mint(address(m), 100 ether);
        m.split();
        assertEq(m.devOwed(), 20 ether);
        assertEq(m.bountyHeld(), 80 ether);

        // Simulate 50% balance seizure (shortfall)
        mockQ.seize(address(m), 50 ether);
        m.split();
        assertEq(m.devOwed(), 10 ether);
        assertEq(m.bountyHeld(), 40 ether);

        // KOL claims while blocked -> enters beneficiaryOwed, not stuck!
        uint64 exp = uint64(block.timestamp + 1 hours);
        bytes memory sig = _signClaim(m, attesterPk, kolWallet, PROOF_HASH, exp, 0);
        m.requestClaim(kolWallet, PROOF_HASH, exp, sig);
        vm.warp(block.timestamp + 6 hours);
        m.finalizeClaim();
        assertEq(m.beneficiaryOwed(), 40 ether);

        // Beneficiary switches wallet to unblocked kolNewWallet & releases
        vm.prank(kolWallet);
        m.setBeneficiary(kolNewWallet);
        m.releaseBeneficiary();
        assertEq(mockQ.balanceOf(kolNewWallet), 40 ether);
        assertEq(m.beneficiaryOwed(), 0);

        // Dev switches payee & releases
        vm.prank(alice);
        m.setPayee(bob);
        m.releaseDev();
        assertEq(mockQ.balanceOf(bob), 10 ether);
        assertEq(m.devOwed(), 0);

        // Stray non-quote token swept to DEAD; bound quote cannot be swept
        ClaimMockERC20 stray = new ClaimMockERC20();
        stray.mint(address(m), 5 ether);
        m.sweep(address(stray));
        assertEq(stray.balanceOf(DEAD), 5 ether);

        vm.expectRevert(GangClaimModule.NotSweepable.selector);
        m.sweep(address(mockQ));
    }

    // ---------------------------------------------------------------- End-to-End GangTaxHandler -> ClaimModule
    function test_end_to_end_real_pool_tax_to_claim_and_burn() public {
        (address tok, GangClaimModule m) = _launchBound(1500, address(0)); // 15% dev, 85% target
        _graduate(tok);
        address p = _curvePair(tok);

        // Real pool sells (keeping price near reference) accumulate token tax in GangTaxHandler
        for (uint256 i; i < 3; i++) {
            address seller = _newAgent();
            (uint256 rT,) = _reserves(tok, p);
            deal(tok, seller, rT / 200);
            _poolSell(tok, p, seller, rT / 200);
            vm.roll(block.number + 1);
            vm.warp(block.timestamp + 1 minutes);
        }

        // Keeper swaps tax tokens on pair and pushes quote to GangClaimModule
        uint256 chunk = handler.maxChunk(tok);
        assertGt(chunk, 0, "handler should have swappable tax chunk");
        vm.prank(keeper);
        handler.process(tok, chunk, 1);

        uint256 taxArrived = m.unsplit();
        assertGt(taxArrived, 0, "claim module should receive real pool tax");

        // Keeper syncs graduation and splits tax: 15% to alice, 85% to bountyHeld
        uint256 aliceBefore = wbnb.balanceOf(alice);
        vm.prank(keeper);
        m.work(0);
        uint256 expectedDev = (taxArrived * 1500) / 10_000;
        assertEq(wbnb.balanceOf(alice) - aliceBefore, expectedDev);
        assertEq(m.bountyHeld(), taxArrived - expectedDev);
    }

    // ---------------------------------------------------------------- TWAP Sandwich Protection
    function test_twap_blocks_burn_when_spot_spikes_over_2pct() public {
        (address tok, GangClaimModule m) = _launchBound(0, address(0));
        _graduate(tok);
        address p = _curvePair(tok);

        vm.prank(keeper);
        m.work(0); // sync grad
        wbnb.mintUnlimited(address(m), 2 ether);
        vm.warp(m.claimDeadline());
        vm.prank(keeper);
        m.work(0); // expire -> BURNING

        // Record initial TWAP observation
        vm.prank(keeper);
        m.work(0);
        vm.warp(block.timestamp + 10 minutes);

        // Manipulate spot price upward by >5% via large WBNB injection into pair + swap
        wbnb.mintUnlimited(p, 5 ether);
        (uint256 rT, uint256 rQ) = _reserves(tok, p);
        uint256 out = (5 ether * 9975 * rT) / (rQ * 10_000 + 5 ether * 9975);
        bool tokenIs0 = IERC20(tok) == IERC20(address(uint160(uint256(bytes32(0))))) ? false : true;
        // Use low-level check of pair.token0()
        (, bytes memory ret) = p.staticcall(abi.encodeWithSignature("token0()"));
        tokenIs0 = abi.decode(ret, (address)) == tok;
        vm.prank(stranger);
        if (tokenIs0) {
            (bool ok,) = p.call(abi.encodeWithSignature("swap(uint256,uint256,address,bytes)", out, 0, stranger, ""));
            assertTrue(ok);
        } else {
            (bool ok,) = p.call(abi.encodeWithSignature("swap(uint256,uint256,address,bytes)", 0, out, stranger, ""));
            assertTrue(ok);
        }

        // Spot is now far above 10-min TWAP -> burnChunk must refuse to buy (returns 0, 0)
        (uint256 qIn, uint256 burned) = m.burnChunk(0);
        assertEq(qIn, 0);
        assertEq(burned, 0);
        assertEq(m.buybackLeft(), 2 ether);
    }

    // ---------------------------------------------------------------- Bind & Impl Security + Key Rotation
    function test_bind_guards_impl_protection_and_attester_rotation() public {
        // Implementation itself cannot be initialized
        GangClaimModule impl = GangClaimModule(factory.implementation());
        vm.expectRevert(GangClaimModule.NotClone.selector);
        impl.initialize(alice, address(0xabcd), address(wbnb), 1, TARGET_GITHUB, CLAIM_DAYS, 0, address(0));

        // Wrong token on bind reverts
        address predicted = _nextToken(alice);
        GangClaimModule m = _cloneClaim(alice, predicted, address(wbnb), 3, TARGET_GITHUB, CLAIM_DAYS, 0, address(0));
        vm.expectRevert(GangClaimModule.WrongToken.selector);
        m.bind(address(0x1111));

        // Bind real token, double bind reverts
        IGangLaunchpad.TaxConfig memory tax =
            IGangLaunchpad.TaxConfig({buyTaxBps: TAX, sellTaxBps: TAX, dividendBps: 0, recipient: address(m)});
        address tok = _createT(alice, address(wbnb), tax);
        m.bind(tok);
        vm.expectRevert(GangClaimModule.AlreadyBound.selector);
        m.bind(tok);

        // Attester rotation on registry takes effect immediately on existing clone
        uint256 newPk = 0xB0B516;
        address newAttester = vm.addr(newPk);
        vm.prank(owner);
        registry.setAttester(newAttester);

        uint64 exp = uint64(block.timestamp + 1 hours);
        bytes memory oldSig = _signClaim(m, attesterPk, kolWallet, PROOF_HASH, exp, 0);
        vm.expectRevert(GangClaimModule.BadSignature.selector);
        m.requestClaim(kolWallet, PROOF_HASH, exp, oldSig);

        bytes memory newSig = _signClaim(m, newPk, kolWallet, PROOF_HASH, exp, 0);
        m.requestClaim(kolWallet, PROOF_HASH, exp, newSig);

        // Guardian can reject even after claimUnlockAt as long as not finalized yet, then immediate expire if past deadline
        vm.warp(m.boundAt() + 30 days + 1);
        vm.prank(guardian);
        m.rejectClaim("late hijack caught");
        m.expire();
        assertEq(uint8(m.state()), uint8(GangClaimModule.ClaimState.BURNING));
    }

    // ---------------------------------------------------------------- Fuzz: Accounting Conservation
    function testFuzz_split_accounting_conservation(uint16 cBps, uint96 seedAmt, uint96 tax1, uint96 tax2) public {
        cBps = uint16(bound(cBps, 0, 2000));
        seedAmt = uint96(bound(seedAmt, 1, 50 ether));
        tax1 = uint96(bound(tax1, 1, 50 ether));
        tax2 = uint96(bound(tax2, 1, 50 ether));

        (, GangClaimModule m) = _launchBound(cBps, address(0));

        // 1. Seed donation (100% to bounty)
        wbnb.mintUnlimited(stranger, seedAmt);
        vm.startPrank(stranger);
        wbnb.approve(address(m), seedAmt);
        m.fund(seedAmt);
        vm.stopPrank();
        assertEq(wbnb.balanceOf(address(m)), m.bountyHeld());

        // 2. Tax arrival while PENDING
        uint256 aliceBefore = wbnb.balanceOf(alice);
        wbnb.mintUnlimited(address(m), tax1);
        m.split();
        uint256 dev1 = (uint256(tax1) * cBps) / 10_000;
        assertEq(wbnb.balanceOf(alice) - aliceBefore, dev1);
        assertEq(m.bountyHeld(), uint256(seedAmt) + (uint256(tax1) - dev1));
        assertEq(wbnb.balanceOf(address(m)), m.bountyHeld() + m.buybackLeft() + m.beneficiaryOwed() + m.devOwed());

        // 3. Second tax arrival after CLAIMED
        uint64 exp = uint64(block.timestamp + 1 hours);
        bytes memory sig = _signClaim(m, attesterPk, kolWallet, PROOF_HASH, exp, 0);
        m.requestClaim(kolWallet, PROOF_HASH, exp, sig);
        vm.warp(block.timestamp + 6 hours);
        m.finalizeClaim();
        assertEq(wbnb.balanceOf(address(m)), 0);

        uint256 kolBefore = wbnb.balanceOf(kolWallet);
        wbnb.mintUnlimited(address(m), tax2);
        m.split();
        uint256 dev2 = (uint256(tax2) * cBps) / 10_000;
        assertEq(wbnb.balanceOf(kolWallet) - kolBefore, uint256(tax2) - dev2);
        assertEq(wbnb.balanceOf(address(m)), 0);
    }

    // ---------------------------------------------------------------- Review Regression Tests
    function test_review_regressions_fund_deadline_canExpire_and_pending_work_split() public {
        // Case 1: fund / fundBnb revert ClaimDeadlinePassed once deadline passes even before expire() is called
        (address tok1, GangClaimModule m1) = _launchBound(1000, address(0));
        _graduate(tok1);
        vm.prank(keeper);
        m1.work(0); // sync graduation

        // While PENDING & graduated, keeper auto-splits incoming tax >= WORK_MIN_BPS
        wbnb.mintUnlimited(address(m1), 0.5 ether);
        (bool due,) = m1.previewWork();
        assertTrue(due, "keeper should split pending post-grad tax");
        uint256 aliceBefore = wbnb.balanceOf(alice);
        vm.prank(keeper);
        m1.work(0);
        assertEq(wbnb.balanceOf(alice) - aliceBefore, 0.05 ether);
        assertEq(m1.bountyHeld(), 0.45 ether);
        (due,) = m1.previewWork();
        assertFalse(due, "no work due after split");

        // Past claimDeadline (before expire() is called): fund & fundBnb MUST revert ClaimDeadlinePassed
        vm.warp(m1.claimDeadline());
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        vm.expectRevert(GangClaimModule.ClaimDeadlinePassed.selector);
        m1.fundBnb{value: 0.1 ether}();

        wbnb.mintUnlimited(stranger, 1 ether);
        vm.startPrank(stranger);
        wbnb.approve(address(m1), 0.1 ether);
        vm.expectRevert(GangClaimModule.ClaimDeadlinePassed.selector);
        m1.fund(0.1 ether);
        vm.stopPrank();

        // Case 2: Token graduated on pad BEFORE day 30, unsynced (gradAt == 0), now past day 30:
        // canExpire() MUST be false (matches expire() reverting NotExpired), effectiveDeadline() == now + claimDuration
        (address tok2, GangClaimModule m2) = _launchBound(0, address(0));
        _graduate(tok2);
        assertEq(m2.gradAt(), 0);
        vm.warp(m2.boundAt() + 31 days);
        assertFalse(m2.canExpire(), "unsynced graduated token must not report canExpire");
        assertEq(m2.effectiveDeadline(), uint64(block.timestamp) + CLAIM_DAYS);
        vm.expectRevert(GangClaimModule.NotExpired.selector);
        m2.expire();
    }
}
