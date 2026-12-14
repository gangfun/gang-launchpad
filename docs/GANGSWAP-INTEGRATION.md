# GangSwap integration guide

For wallets, aggregators, DEX screeners, keepers and bots. GangSwap is an optional graduation venue for GangLaunchpad 3.0 tokens on BNB Chain: a Uniswap/Pancake V2 style pair with a 1% fee and a **virtual quote reserve**. Status: **open on BNB mainnet since block 135505289 (2026-11-24 17:46 UTC)** (v1/v2 WBNB, v2 GANG, and multi-quote v3 deployed 2026-12-09). The contracts had several internal reviews and no external audit.

Contracts are not upgradeable. A new version is a new set of contracts; a token stays on the version it was created with, and older versions keep working. Support a list of factories, not one.

There are three versions. **v1** is described below the address tables. **v2** differs in fees, quotes and swap checks: see [GangSwap v2](#gangswap-v2). **v3** (multi-quote) reuses the v2 pair/factory/router math and extends Migrator, Boost and Fees to serve arbitrary 18-decimal ERC-20 quotes from one shared stack: see [GangSwap v3 (multi-quote)](#gangswap-v3-multi-quote). Tell them apart by `pair.factory()` (or by `pad.gangSwapMigratorOf(token)`); `pad.getTokenInfo` reports status 4 for all versions.

## Addresses (BNB mainnet, chain 56)

Common:

| Contract | Address |
|---|---|
| GangLaunchpad 3.0 | `0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29` |
| WBNB | `0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c` |
| GANG | `0x0c63a19118c014209333290868b33c396f6cb405` |

v1 (WBNB):

| Contract | Address |
|---|---|
| GangSwapFactory | `0xd0C15eB66e08596F9F534d0051F691b86Bc584F5` |
| GangSwapRouter | `0xd685e3432472d0da34903888f96b0D0221bC779c` |
| GangSwapMigrator | `0x22e13298D48100420F2F386D70D18E498161B20b` |
| GangSwapBoost | `0x42A3dBcBb2339f52AE332cc480766003C43f1416` |
| GangSwapFees | `0xa9D9a67D724d487f843d37db92162F6728c58900` |

v1 pair init code hash: `0x118a6e086410ad99bc0968c3a4afdce6653288e14174b6248da8a05b0693e13b`.

v2 (WBNB):

| Contract | Address |
|---|---|
| GangSwapV2Factory | `0x9FAE6b2e1E8c2D6dDCfB5aC0fcA355d9d4D85778` |
| GangSwapV2Router | `0x4e3Cb8c1974F49ac4DdD1747eaA59f8f6Fe7DABb` |
| GangSwapV2Migrator | `0xAEFD8822DB56D81d809f693678f4Dfc929175b12` |
| GangSwapV2Boost | `0xAb952B1dc9c9A49d4e4e1B19de475737F1103cb6` |
| GangSwapV2Fees | `0xF26a127b7ae75F9cFb1fb76E8BfD31E8d96edC84` |

v2 (GANG):

| Contract | Address |
|---|---|
| GangSwapV2Factory | `0x1680eF4f7626F4EE8bEF67d5977da82993251484` |
| GangSwapV2Router (`WETH() == GANG`) | `0x259eeEBA195d0d28F76AE42Cc43f62C761739574` |
| GangSwapV2Migrator | `0x9BaFDE820C834bc5EccF7E98345e9DeBd87D3C5C` |
| GangSwapV2Boost | `0x39B0a809a84F80D7Dd1ac3074b493FC96e0Afc5c` |
| GangSwapV2Fees | `0x8392D62A9a26f29E4098E6241d04A7002C964b1a` |

v3 (Multi-Quote — shared across any eligible 18-decimal ERC-20 quote):

| Contract | Address |
|---|---|
| GangSwapV2Factory (v3) | `0x16c98160ECF91edb2fF437114e2C35f7F325F395` |
| GangSwapV2Router (v3, `WETH() == WBNB`) | `0xA6Fc5DDeDf214340c07c54Eea344fDb013e0255E` |
| GangSwapV3Migrator | `0x1C8F7C998d6908B6DC6bDFA8cd73420E5d21D70C` |
| GangSwapV3Boost | `0x668a90cdAdD6D3AF25C75e45F54Da6549C6eeB71` |
| GangSwapV3Fees | `0x4749E94dDE232d30f5dce06E4B06bCC64744B440` |

v2 / v3 pair init code hash: `0x7d0ae8a9907b33dcd44d9c41729c9d2921dab9e5a948210209b1e2a61646904c`.

A throwaway mainnet stack with the same code over real WBNB has one graduated pair with its buy-back finished. It holds about 0.05 WBNB; use it for integration tests only, it is not a market to list:

| Contract | Address |
|---|---|
| Pad | `0xa5Ed346AfB5cD8D7CdDce8a02d0D55b51EC0198B` |
| Migrator | `0x4F53325AD55536d70Bd68131FFE27C807D27497c` |
| Factory | `0x0053eb9B66DB1d5D2fE5dDF84f9CB3E487c83121` |
| Router | `0x71310eAf34584389408D8847a3ef86482B9998Db` |
| Token (token0) | `0xb532b2374B820a74916311d46B8AcF02804E791f` |
| Pair (token1 = WBNB) | `0x52c9843cfCdeC52363BB5B8027478C172581b40D` |

## Addresses (BNB testnet, chain 97)

v1:

| Contract | Address |
|---|---|
| GangSwapFactory | `0x90aF66E555E8C90fFFd0780cF4ca56A8313CEA36` |
| GangSwapRouter | `0x1EAdAEe9b7C04Db9b828CcC342c3Ef2355722d94` |
| GangSwapMigrator | `0x1B942d7eA4B9C2229e6776150d989ab1E6aDD36A` |
| GangLaunchpad 3.0 | `0x0508232833aE6849c03b28F7aA248BBd5cFCceE2` |
| WBNB | `0xae13d989daC2f0dEbFf460aC112a837C89BAa7cd` |

This version has no graduated pair yet. A throwaway stack with the same GangSwap code over a mock WBNB has two:

| | Set A | Set B |
|---|---|---|
| Token | `0xA52AF3F9f6c351D82d35FEB270b9FbA018bd6f48` | `0x09455103A6411582373371DDb48c6797177158A1` |
| Pair | `0x43b45367beDf402C6c3DA2eDa011427C041bAEfb` | `0xb238f10c852F9A1017E2a628aAA2203E2C537289` |
| Router | `0x5208FB39e8b219e08381E76a6a13Ad9c35668902` | `0x474F382f2D4Bf6B328d2540Ef1771AD76f83BaC8` |

Mock WBNB (both): `0x4054E65E4c73cA0Abc30239C012D31DA34361F74`.

v2 (WBNB, new GangSwap tokens on the testnet pad use it since 2026-11-26):

| Contract | Address |
|---|---|
| GangSwapV2Factory | `0x172f7c853f590E01F10167A6850B74a86746689a` |
| GangSwapV2Router | `0xbf433dDf64f64f4Fcd57C987AD002c5530E91d9D` |
| GangSwapV2Migrator | `0x343767BE5FB3A0F5906788B56B7120bE508f2D1E` |
| GangSwapV2Boost | `0x18F6117796f2c90A86b4D159FF733e60b59ad705` |
| GangSwapV2Fees | `0x466Da84c5E4979f212f6cac53BF85a89108a8fe3` |

v2 (Test GANG):

| Contract | Address |
|---|---|
| GangSwapV2Factory | `0xf990ec8fee09651c89a222dda248571860d5ec85` |
| GangSwapV2Router (`WETH() == tGANG`) | `0xa52b007138f85714ac47c171c7a125acae1ca3bc` |
| GangSwapV2Migrator | `0xb6669ebf864f0bfb95f94bcab94ff08eedc34f1f` |
| GangSwapV2Boost | `0x9c4debedc0c64e809dc544cf9e633a57bf5dd097` |
| GangSwapV2Fees | `0xa0ef393dc148a34c3dbbbd49c96510792eb45f62` |

v3 (Multi-Quote — live on testnet since 2026-12-09):

| Contract | Address |
|---|---|
| GangSwapV2Factory (v3) | `0x3898b3a0298420BDFa5Aa61c745a95c560254881` |
| GangSwapV2Router (v3, `WETH() == WBNB`) | `0x159D6a06C87FD40BA28885a73346018a63b72bb5` |
| GangSwapV3Migrator | `0xd1Ff119aB9CE8641eFbC07Aa8d46AFE26fd89423` |
| GangSwapV3Boost | `0x82E7860A3D2c350AC039F6106aA61BBbf28e174E` |
| GangSwapV3Fees | `0x0AE1031e752Af587887eABf82B1be109870087b2` |

v2 / v3 pair init code hash: `0x7d0ae8a9907b33dcd44d9c41729c9d2921dab9e5a948210209b1e2a61646904c`.

## How a token gets here

1. Created on GangLaunchpad 3.0 as `kindOf(token) == 4` (event `GangSwapCreated(address indexed token, address indexed migrator)`); it trades on the pad's curve.
2. At graduation the pair is created and all LP is minted to `0x…dEaD` (plus V2's minimum liquidity to the zero address) (`Transfer`, `PairCreated`, `GangSwapMigrated`). Only GangSwapMigrator can create pairs; nobody can add or remove liquidity afterwards.
3. `pad.getTokenInfo(token)` returns status **4** with the GangSwap pair and a 100 bps fee. Status 2 is PancakeSwap; do not treat 4 as 2. Anyone can create an unrelated PancakeSwap pair of such a token: it is not its graduation pool.

Verify a pair: `factory.getPair(token, quote) == pair` (where `quote` is `WBNB` for WBNB pairs, `GANG` for GANG pairs, or the token's ERC-20 quote in v3), and `pad.gangSwapMigratorOf(token)` is the migrator of that factory.

## The virtual reserve

The pair stores `virtualReserve()` = V (the raise × tokens left for the pool / total supply = 20% of the raise; fixed for the pair's life). Its quote side is:

- `getReserves()` and `Sync`: **effective** reserves = real + V. Use these for prices and quotes.
- `realQuoteReserve()`: effective − V. Use this for **liquidity / TVL**.
- `feeAccrued()`: quote fees held for collection, in the pair's balance but not in the reserves.
- `balanceOf(pair)` of the quote = `quoteBalanceBase()` + any input not yet swapped, where `quoteBalanceBase()` = real + `feeAccrued`. So `balanceOf(pair) < reserve` on the quote side is normal.

The real quote reserve cannot go negative: pricing is constant product on the effective reserves.

## Quotes

v1: standard V2 with a 1% input fee on effective reserves (v2 sells differ, see below):

```
inWithFee = amountIn * 9900
amountOut = inWithFee * reserveOut / (reserveIn * 10000 + inWithFee)
```

The fee leaves the pool: on buys the quote fee is set aside (70% creator, 30% platform), on sells the token fee is burned. After a trade, `reserveIn` grows by `amountIn` minus the fee. If you model the fee as staying in the pool, a second trade on the same pair in the same transaction is misquoted.

## Executing

`GangSwapRouter` has the V2 router's swap functions (`swapExactETHForTokens`, `swapExactTokensForETH`, the fee-on-transfer variants, `getAmountsOut`, …) and no liquidity functions. The init code hash differs from Pancake's: read `factory.INIT_CODE_PAIR_HASH()`.

Calling the pair directly: transfer the input, then `swap(amount0Out, amount1Out, to, "")`. Flash swaps (non-empty `data`) revert.

**Executors that compute the input from balances must change one thing.** For quote input use

```
amountIn = balanceOf(pair) - pair.quoteBalanceBase()
```

not `balanceOf(pair) - reserve`. With the latter a small buy underflows and reverts; a larger one silently receives too few tokens (the difference stays in the pool). Token input works as in V2.

## Events for indexers

V2 `Swap`, `Sync` (effective reserves), `Mint` (once), plus `FeeTaken(feeQuote, feeTokenBurned)` and `FeesClaimed(to, amount)`. Right after graduation a scheduled buy-back (40 steps, at least 8 s apart) buys from the pair and sends the tokens to `0x…dEaD`; these are ordinary `Swap` events with `to = 0x…dEaD` and `BoostStep` on GangSwapBoost.

## GangSwap v2

Same pair layout, virtual reserve, one-shot liquidity, buy-back schedule and router functions as v1. The differences:

**Fees are always paid in the pair's quote (WBNB, GANG, or the token's ERC-20 quote in v3).** Buys: 1% of the quote in, as v1. Sells: no fee on the token side and no burn; the pool pays `n + fs` of the quote, the recipient gets `n`, and `fs = ceil(n / 99)` (about 1% of the gross) goes to `feeAccrued`.

**Quotes: call the pair.** `getAmountOut(uint amountIn, address tokenIn)` and `getAmountIn(uint amountOut, address tokenOut)` on the pair give exact quotes in both directions (effective reserves `q` quote, `t` token):

```
buy,  quote in A:      out = floor(99·A·t / (100·q + 99·A))
sell, tokens in X:     g = floor(X·q / (t + X)),  out = g − ceil(g / 100)
sell, quote out n:     d = n + ceil(n / 99),      in = ceil(t·d / (q − d))
```

The v1 / standard V2 formula overquotes v2 sells; such a swap reverts on K (no loss, but a failed trade). The router's pure `getAmountOut(uint,uint,uint)` / `getAmountIn(uint,uint,uint)` are the buy formula only; its `getAmountsOut` / `getAmountsIn` use the pair views. The pair views have the same signature as Solidly-style pairs, but the pair is not a Solidly pool.

**Swap checks.** A swap must move the quote (`NO_QUOTE_MOVEMENT`), and `to` may not be the pair. When tokens are both sent in and taken out in one call, the token input counts at 99% in the K check. Balance-based executors still compute quote input with `balanceOf(pair) − quoteBalanceBase()`.

**Fee split.** While the token's buy-back still holds quote, for 60 seconds after its last step, and for the first fee collection after that, all quote fees go to the platform; from then on 70% to the creator and 30% to the platform. `GangSwapV2Fees` emits `WindowClosed(token)` at that first collection; anyone can trigger it with `collect(pair)`. Each buy-back step books the pair's fees to the platform.

**Events.** `FeeTaken(feeQuote, feeTokenBurned)`: in v2 `feeTokenBurned` is always 0 and a sell's fee is in `feeQuote`, so do not infer the direction from it; use the `Swap` amounts (`Swap` reports the net quote out). For both versions the reserves change by `quote in − quote out − feeQuote` and `token in − token out − feeTokenBurned`. Fees: `FeesCollected(pair, token, amount, toCreator)` (`toCreator = 0` while the window is open), `WindowClosed(token)`, `CreatorFeeClaimed`, `PlatformFlushed`, `PlatformDeferred`. Donations and `skim` have no pair event; a `Swap` input can include an earlier unsynced donation (as v1).

## GangSwap v3 (multi-quote)

Multi-Quote GangSwap v3 reuses the exact `GangSwapV2Factory`, `GangSwapV2Pair` and `GangSwapV2Router` bytecode and pricing math from v2, while replacing `Migrator`, `Boost` and `Fees` with quote-aware contracts (`GangSwapV3Migrator`, `GangSwapV3Boost`, `GangSwapV3Fees`) so one deployment serves any eligible 18-decimal ERC-20 quote without redeploying per quote.

Key differences from v2 for integrators, keepers and indexers:

- **Pad discovery & routing.** `pad.gangSwapDefaultMigrator()` returns the shared v3 migrator (`0` when closed). `pad.gangSwapMigratorFor(quote)` resolves the active migrator for a quote (dedicated per-quote migrator takes precedence over the shared v3 default; blocked quotes return `0`). `pad.gangSwapMigratorOf(token)` remains the single source of truth for any existing token.
- **Pair verification.** Verify pairs against the token's own quote (`factory.getPair(token, quote) == pair`), not always `WBNB`.
- **Router `WETH()`.** The shared v3 `GangSwapV2Router` is deployed with chain `WBNB` as `WETH()`. Non-WBNB quote pairs trade via `swapExactTokensForTokens` (`[quote, token]` / `[token, quote]`); do not compare `router.WETH()` against `quote` for v3 pairs.
- **`GangSwapV3Boost.boosts(token)` returns 6 fields** (v1/v2 returned 5):
  ```solidity
  (address pair, uint64 lastStepAt, bool quoteIs0, address quote, uint128 v, uint128 left)
  ```
  `nextStep(token)` and `step(token)` keep the same signatures as v2. Keepers must monitor `GangSwapV3Boost` alongside the v1/v2 Boost contracts and parse `BoostRegistered(address indexed token, address indexed pair, address indexed quote, uint256 v)`.
- **`GangSwapV3Fees` ABI & events carry `quote`:**
  - `claim(address token, address to)` and `collect(address pair)` keep the same signatures as v2.
  - Platform flush is per-quote: `pendingPlatformOf(address quote)` and `flushPlatform(address quote)`.
  - Events include `quote`:
    - `FeesCollected(address indexed pair, address indexed token, address indexed quote, uint256 amount, uint256 toCreator)`
    - `PlatformFlushed(address indexed quote, uint256 amount)`
    - `PlatformDeferred(address indexed quote, uint256 pending)`
    - `CreatorFeeClaimed(address indexed token, address indexed creator, address to, address quote, uint256 amount)`
    - `WindowClosed(address indexed token)` (unchanged)

## Checklist

- [ ] Factory list per version (v1 WBNB, v2 WBNB, v2 GANG, v3 Multi-Quote); LP burned at `0x…dEaD` is the liquidity lock.
- [ ] Price from effective reserves, liquidity from `realQuoteReserve()`.
- [ ] 1% fee, taken out of the pool (v1 sells: in tokens, burned; v2/v3: always in the pair's quote).
- [ ] v2/v3: quotes from the pair views; direction from `Swap`, not from `FeeTaken`.
- [ ] v3: `boosts(token)` decoded as 6-tuple with `quote`; v3 Fees events decoded with `quote`; router verified with `WETH() == WBNB`.
- [ ] Keepers: watch `GangSwapV3Boost` (`step(token)`) and `GangSwapV3Fees` (`collect(pair)` after grace window / `flushPlatform(quote)` if deferred).
- [ ] Balance-based executors use `quoteBalanceBase()`.
- [ ] Tokens: standard ERC-20, no transfer tax in this version, transfers limited on the curve before graduation.

Source: `gangswap/src/` (v1), `gangswap/src/v2/` (v2) and `gangswap/src/v3/` (v3). Design: `docs/SPEC-GANGSWAP-2026-11-22.md` and `docs/SPEC-GANGSWAP-MULTI-QUOTE.md` (Chinese).
