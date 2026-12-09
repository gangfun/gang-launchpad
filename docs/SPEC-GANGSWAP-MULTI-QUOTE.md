# GangSwap v3 Multi-Quote Specification

## Goal

Allow a single shared GangSwap v3 deployment (`GangSwapV3Migrator`, `GangSwapV3Boost`, `GangSwapV3Fees` wired to a fresh `GangSwapV2Factory` and `GangSwapV2Router`) to serve multiple non-WBNB quote tokens on `GangLaunchpad 3.0`, without deploying a new 5-contract set or integrating a new Factory/Router per quote.

## Architecture

### 1. GangSwap v3 (`gangswap/src/v3/`)

Reuses `GangSwapV2Pair` (`GangSwapV2Factory`) and `GangSwapV2Router` (with `WETH = WBNB`, preserving the existing v2 router bytecode & `INIT_CODE_PAIR_HASH`):

- **`GangSwapV3Migrator`**:
  - Removes the single `immutable quote`; `quote()` returns `address(0)` so `Pad3GangSwapModule` distinguishes multi-quote migrators from single-quote v1/v2 migrators.
  - Verifies exact balance deltas at both `pair` and `boost` during `migrate()` (`FeeOnTransferToken` / `FeeOnTransferQuote`).
  - Records `pairOf[token]` alongside `padOf[pair]`.
- **`GangSwapV3Boost`**:
  - Stores `quote` per token inside `Boost`.
  - Measures actual quote received by `pair` before calling `getAmountOut` so a quote that activates a transfer fee post-graduation does not permanently brick buy-back steps.
- **`GangSwapV3Fees`**:
  - Keeps the v2 boost-window fee split (100% platform through the first collection after the boost window + 60s grace, then 70% creator / 30% platform).
  - Isolates pending platform fees per quote (`pendingPlatformOf[quote]`) and flushes non-blockingly (`_tryForceApprove` + `try bucket.notifyAccrual`), so one paused or broken quote never blocks creator claims or platform fee flushes for other quotes.
  - **Event signatures (different from v2 — include `quote`)**:
    - `FeesCollected(address indexed pair, address indexed token, address indexed quote, uint256 amount, uint256 toCreator)`
    - `PlatformFlushed(address indexed quote, uint256 amount)`
    - `PlatformDeferred(address indexed quote, uint256 pending)`
    - `CreatorFeeClaimed(address indexed token, address indexed creator, address to, address quote, uint256 amount)`

### 2. Pad 3.0 (`src/gang/`)

Appends to `Pad3GangSwapStore.Layout` (ERC-7201 namespace, upgrade-safe):

- `defaultMigrator`: shared multi-quote GangSwap v3 migrator (`migrator.quote() == address(0)`).
- `allowAnyQuote`: defaults to `false` (Phase 1: `QuoteRegistry.isQuoted(quote)` whitelist). When enabled (Phase 2), any eligible 18-decimal ERC-20 meeting `anyQuoteMinDepthBnb` may use `defaultMigrator`.
- `anyQuoteMinDepthBnb`: minimum reference-pool depth (BNB equivalent) for unquoted creates when `allowAnyQuote == true`; passing `0` selects the default `20 ether`, and `gangSwapAnyQuoteConfig()` returns the effective floor.
- `quoteBlocked`: per-quote emergency block on GangSwap without delisting the quote from `QuoteRegistry` (so normal curve modules remain unaffected). Calling `setGangSwapMigratorFor(quote, address(0))` for a non-WBNB quote also sets `quoteBlocked[quote] = true` so existing emergency close batches reliably close the quote instead of falling back to `defaultMigrator`; calling `setGangSwapMigratorFor(quote, nonZero)` clears `quoteBlocked[quote]`, and `setGangSwapQuoteBlocked(quote, false)` explicitly opts a closed quote into `defaultMigrator`.

Resolution priority in `Pad3GangSwapStore.migratorFor(quote, wbnb, quoteRegistry)`:

1. `quote == address(0)` -> `address(0)`
2. `quote == wbnb` -> `migrator` (dedicated WBNB slot, unchanged)
3. `quoteBlocked[quote]` -> `address(0)`
4. `quoteMigrator[quote] != address(0)` -> `quoteMigrator[quote]` (dedicated single-quote slot, e.g. GANG v2, keeps fixed-grad rule)
5. `defaultMigrator != address(0)` and (`allowAnyQuote || quoteRegistry.isQuoted(quote)`) -> `defaultMigrator` (supports fixed `QuoteRegistry.graduationAmount(quote)` when `> 0`, otherwise dynamic `refPool` pricing via `PadCommon.toQuoteWithMinDepth`: 1 BNB floor for listed quotes, `effectiveMinDepthBnb()` for unquoted permissionless quotes).

## Rollout Steps

1. Build & test GangSwap (`forge build --root gangswap && forge test --root gangswap`) and Pad 3.0 (`forge test`).
2. Deploy GangSwap v3 set via `gangswap/script/DeployGangSwapV3.s.sol` and verify with `check(migrator, router)`.
3. Upgrade `GangLaunchpad 3.0` via `script/UpgradeGangLaunchpad3.s.sol`.
4. Generate Safe batches via `script/OpenGangSwapV3.s.sol`:
   - `GANGSWAP_STEP=list`: `v3Migrator.addLaunchpad(pad3)` + `bucket.setOperator(v3Fees, true)`.
   - `GANGSWAP_STEP=open`: `pad3.setGangSwapDefaultMigrator(v3Migrator)`.
5. To enable any vetted quote token on Multi-Quote GangSwap v3 (Phase 1), execute a single Safe tx:
   `QuoteRegistry.setQuote(quote, true, 0)` (dynamic `refPool` pricing) or `setQuote(quote, true, fixed15BnbAmount)`.
