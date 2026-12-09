// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {GangSwapV3Migrator} from "../../src/v3/GangSwapV3Migrator.sol";
import {GangSwapV3Boost} from "../../src/v3/GangSwapV3Boost.sol";
import {GangSwapV3Fees} from "../../src/v3/GangSwapV3Fees.sol";
import {IGangSwapV2Factory, IGangSwapV2Pair} from "../../src/v2/interfaces/IGangSwapV2.sol";
import {MockWBNB, MockToken, MockPad, MockBucket} from "../Mocks.sol";

interface IRouterV3 {
    function factory() external view returns (address);
    function WETH() external view returns (address);
    function swapExactTokensForTokens(uint256, uint256, address[] calldata, address, uint256)
        external
        returns (uint256[] memory);
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256,
        uint256,
        address[] calldata,
        address,
        uint256
    ) external;
    function getAmountsOut(uint256, address[] calldata) external view returns (uint256[] memory);
}

contract MockQuoteERC20 is ERC20 {
    uint256 public feeBps;
    bool public blockApprove;
    bool public dirtyApproveReturn;

    constructor(string memory n, string memory s) ERC20(n, s) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setFeeBps(uint256 bps) external {
        feeBps = bps;
    }

    function setBlockApprove(bool b) external {
        blockApprove = b;
    }

    function setDirtyApproveReturn(bool b) external {
        dirtyApproveReturn = b;
    }

    function approve(address spender, uint256 value) public override returns (bool) {
        if (blockApprove) revert("approve blocked");
        if (dirtyApproveReturn) {
            assembly {
                mstore(0, 2)
                return(0, 32)
            }
        }
        return super.approve(spender, value);
    }

    function _update(address from, address to, uint256 value) internal override {
        if (feeBps > 0 && from != address(0) && to != address(0)) {
            uint256 fee = (value * feeBps) / 10_000;
            super._update(from, address(0xdead), fee);
            super._update(from, to, value - fee);
            return;
        }
        super._update(from, to, value);
    }
}

contract GangSwapV3Test is Test {
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    uint256 constant SUPPLY = 1_000_000_000 ether;
    uint256 constant POOL_TOKENS = 200_000_000 ether;

    MockWBNB wbnb;
    MockQuoteERC20 quoteA;
    MockQuoteERC20 quoteB;
    MockPad pad;
    MockBucket bucket;

    GangSwapV3Migrator migrator;
    GangSwapV3Boost boost;
    GangSwapV3Fees fees;
    IGangSwapV2Factory factory;
    IRouterV3 router;

    address creatorA = makeAddr("creatorA");
    address creatorB = makeAddr("creatorB");
    address trader = makeAddr("trader");

    function setUp() public {
        wbnb = new MockWBNB();
        quoteA = new MockQuoteERC20("Quote A", "QA");
        quoteB = new MockQuoteERC20("Quote B", "QB");
        pad = new MockPad();
        bucket = new MockBucket();

        uint256 n = vm.getNonce(address(this));
        address mAddr = vm.computeCreateAddress(address(this), n);
        address bAddr = vm.computeCreateAddress(address(this), n + 1);
        address fAddr = vm.computeCreateAddress(address(this), n + 2);
        address facAddr = vm.computeCreateAddress(address(this), n + 3);

        migrator = new GangSwapV3Migrator(address(this), facAddr, bAddr);
        boost = new GangSwapV3Boost(mAddr, facAddr);
        fees = new GangSwapV3Fees(facAddr, mAddr, address(bucket), bAddr);
        factory = IGangSwapV2Factory(deployCode("GangSwapV2Pair.sol:GangSwapV2Factory", abi.encode(mAddr, fAddr)));
        router =
            IRouterV3(deployCode("GangSwapV2Router.sol:GangSwapV2Router", abi.encode(address(factory), address(wbnb))));

        assertEq(address(migrator), mAddr);
        assertEq(address(boost), bAddr);
        assertEq(address(fees), fAddr);
        assertEq(address(factory), facAddr);
        assertTrue(migrator.wired());
        assertEq(migrator.quote(), address(0));

        migrator.addLaunchpad(address(pad));
        bucket.setOperator(address(fees), true);
    }

    function _graduate(MockToken tok, MockQuoteERC20 q, address creator, uint256 g)
        internal
        returns (IGangSwapV2Pair p)
    {
        tok.transfer(address(migrator), POOL_TOKENS);
        q.mint(address(migrator), g);
        pad.setCreator(address(tok), creator);
        vm.prank(address(pad));
        p = IGangSwapV2Pair(migrator.migrate(address(tok), address(q), POOL_TOKENS, g));
    }

    function _finishBoost(address tok) internal {
        while (true) {
            (, bool ready) = boost.nextStep(tok);
            (,,,,, uint128 left) = boost.boosts(tok);
            if (left == 0) break;
            if (!ready) vm.warp(vm.getBlockTimestamp() + boost.STEP_GAP());
            boost.step(tok);
        }
    }

    function _buyViaRouter(address tok, MockQuoteERC20 q, uint256 amountIn) internal returns (uint256 out) {
        q.mint(trader, amountIn);
        address[] memory path = new address[](2);
        path[0] = address(q);
        path[1] = tok;
        vm.startPrank(trader);
        q.approve(address(router), amountIn);
        uint256[] memory amounts = router.swapExactTokensForTokens(amountIn, 1, path, trader, vm.getBlockTimestamp());
        vm.stopPrank();
        out = amounts[1];
    }

    function test_multiQuotePairsBoostFeesAndClaimsAreIsolated() public {
        MockToken tokA = new MockToken(address(this));
        MockToken tokB = new MockToken(address(this));

        IGangSwapV2Pair pairA = _graduate(tokA, quoteA, creatorA, 1_000 ether);
        IGangSwapV2Pair pairB = _graduate(tokB, quoteB, creatorB, 5_000 ether);

        assertEq(migrator.pairOf(address(tokA)), address(pairA));
        assertEq(migrator.pairOf(address(tokB)), address(pairB));
        assertEq(factory.allPairsLength(), 2);

        // Run boost on both tokens independently
        _finishBoost(address(tokA));
        _finishBoost(address(tokB));
        assertGt(tokA.balanceOf(DEAD), 0);
        assertGt(tokB.balanceOf(DEAD), 0);

        // Close boost windows after grace period: closing collection books 100% to platform per quote
        vm.warp(vm.getBlockTimestamp() + fees.GRACE() + 1);
        fees.collect(address(pairA));
        fees.collect(address(pairB));
        assertTrue(fees.windowClosed(address(tokA)));
        assertTrue(fees.windowClosed(address(tokB)));
        assertGt(bucket.accruedQuote(address(quoteA)), 0);
        assertGt(bucket.accruedQuote(address(quoteB)), 0);
        assertEq(fees.pendingPlatformOf(address(quoteA)), 0);
        assertEq(fees.pendingPlatformOf(address(quoteB)), 0);

        // Post-window trades split 70% creator / 30% platform in each token's own quote
        uint256 bBeforeA = bucket.accruedQuote(address(quoteA));
        uint256 bBeforeB = bucket.accruedQuote(address(quoteB));
        _buyViaRouter(address(tokA), quoteA, 100 ether);
        _buyViaRouter(address(tokB), quoteB, 200 ether);

        vm.prank(creatorA);
        uint256 paidA = fees.claim(address(tokA), creatorA);
        vm.prank(creatorB);
        uint256 paidB = fees.claim(address(tokB), creatorB);

        assertEq(paidA, 0.7 ether);
        assertEq(quoteA.balanceOf(creatorA), 0.7 ether);
        assertEq(bucket.accruedQuote(address(quoteA)) - bBeforeA, 0.3 ether);

        assertEq(paidB, 1.4 ether);
        assertEq(quoteB.balanceOf(creatorB), 1.4 ether);
        assertEq(bucket.accruedQuote(address(quoteB)) - bBeforeB, 0.6 ether);
    }

    function test_migratorRejectsFeeOnTransferQuote() public {
        MockToken tok = new MockToken(address(this));
        quoteA.setFeeBps(100);
        tok.transfer(address(migrator), POOL_TOKENS);
        quoteA.mint(address(migrator), 1_000 ether);
        pad.setCreator(address(tok), creatorA);

        vm.prank(address(pad));
        vm.expectRevert(GangSwapV3Migrator.FeeOnTransferQuote.selector);
        migrator.migrate(address(tok), address(quoteA), POOL_TOKENS, 1_000 ether);
    }

    function test_boostSurvivesPostGraduationQuoteFee() public {
        MockToken tok = new MockToken(address(this));
        _graduate(tok, quoteA, creatorA, 1_000 ether);

        // Suppose quoteA later activates a 3% transfer fee after graduation
        quoteA.setFeeBps(300);
        (uint256 quoteIn, uint256 tokensOut) = boost.step(address(tok));
        assertGt(quoteIn, 0);
        assertGt(tokensOut, 0);
        assertGt(tok.balanceOf(DEAD), 0);
    }

    function test_brokenQuoteDoesNotBlockOtherQuotePlatformFlushOrCreatorClaim() public {
        MockToken tokA = new MockToken(address(this));
        MockToken tokB = new MockToken(address(this));
        IGangSwapV2Pair pairA = _graduate(tokA, quoteA, creatorA, 1_000 ether);
        IGangSwapV2Pair pairB = _graduate(tokB, quoteB, creatorB, 1_000 ether);

        _finishBoost(address(tokA));
        _finishBoost(address(tokB));
        vm.warp(vm.getBlockTimestamp() + fees.GRACE() + 1);
        fees.collect(address(pairA));
        fees.collect(address(pairB));

        // Break quoteA's approve (simulating a paused/malicious quote)
        _buyViaRouter(address(tokA), quoteA, 100 ether);
        _buyViaRouter(address(tokB), quoteB, 100 ether);
        quoteA.setBlockApprove(true);

        // Creator of tokA can still claim their 70% fee; platform's 30% stays deferred in pendingPlatformOf[quoteA]
        vm.prank(creatorA);
        uint256 paidA = fees.claim(address(tokA), creatorA);
        assertEq(paidA, 0.7 ether);
        assertEq(fees.pendingPlatformOf(address(quoteA)), 0.3 ether);

        // quoteB flushes completely unaffected!
        uint256 bBeforeB = bucket.accruedQuote(address(quoteB));
        vm.prank(creatorB);
        uint256 paidB = fees.claim(address(tokB), creatorB);
        assertEq(paidB, 0.7 ether);
        assertEq(fees.pendingPlatformOf(address(quoteB)), 0);
        assertEq(bucket.accruedQuote(address(quoteB)) - bBeforeB, 0.3 ether);

        // Non-boolean dirty 32-byte return from approve (e.g. uint256(2)) also never reverts claim / flushPlatform
        quoteA.setBlockApprove(false);
        quoteA.setDirtyApproveReturn(true);
        fees.flushPlatform(address(quoteA));
        assertEq(fees.pendingPlatformOf(address(quoteA)), 0.3 ether);

        // Once quoteA recovers, flushPlatform(quoteA) clears pendingPlatformOf[quoteA]
        quoteA.setDirtyApproveReturn(false);
        uint256 bBeforeA = bucket.accruedQuote(address(quoteA));
        fees.flushPlatform(address(quoteA));
        assertEq(fees.pendingPlatformOf(address(quoteA)), 0);
        assertEq(bucket.accruedQuote(address(quoteA)) - bBeforeA, 0.3 ether);
    }

    function test_migratorRejectsDuplicateTokenMigrationAcrossQuotes() public {
        MockToken tok = new MockToken(address(this));
        _graduate(tok, quoteA, creatorA, 1_000 ether);

        tok.transfer(address(migrator), POOL_TOKENS);
        quoteB.mint(address(migrator), 1_000 ether);
        vm.prank(address(pad));
        vm.expectRevert(GangSwapV3Migrator.AlreadyMigrated.selector);
        migrator.migrate(address(tok), address(quoteB), POOL_TOKENS, 1_000 ether);
    }

    function test_routerInitCodeHashMatchesFactory() public view {
        bytes memory needle = abi.encodePacked(hex"7f", factory.INIT_CODE_PAIR_HASH());
        bytes memory code = address(router).code;
        uint256 hits;
        for (uint256 i; i + needle.length <= code.length; i++) {
            uint256 j;
            while (j < needle.length && code[i + j] == needle[j]) j++;
            if (j == needle.length) hits++;
        }
        assertEq(hits, 1);
    }
}
