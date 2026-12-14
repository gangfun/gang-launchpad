import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import test from 'node:test'
import { encodeAbiParameters, encodeEventTopics, zeroAddress } from 'viem'
import { decodeLogs } from '../src/chain.js'
import { GANG_QUOTE, PAD3_GEN, padNets } from '../src/gangpad.js'
import {
  GANGSWAP_EVENT_ABIS,
  GANGSWAP_V3_FEES_ABI,
  GANGSWAP_VERSIONS,
  checkRouter,
  gangSwapFeeOf,
  gangSwapSupport,
  gangSwapVersion,
  gangSwapView,
} from '../src/gangswap.js'
import { venueRefusal } from '../src/venue.js'

const ARTIFACT2 = readFileSync(new URL('./fixtures/gangswap-v2-router.hex', import.meta.url), 'utf8').trim()
const ZERO_SITE = `7f${'0'.repeat(64)}`
const push = (a) => `7f${a.slice(2).toLowerCase().padStart(64, '0')}`
const deployedV3 = (factory, wbnb, sites) => {
  let i = 0
  return ARTIFACT2.replaceAll(ZERO_SITE, () => push(sites[i++] === 'F' ? factory : wbnb))
}

test('GangSwap deployments are scoped to the network and quote', async () => {
  const testnet = { ...padNets('v3').testnet, gen: PAD3_GEN }
  const mainnet = { ...padNets('v3').mainnet, gen: PAD3_GEN }
  const [gang] = GANGSWAP_VERSIONS.testnet.GANG
  const [wbnb] = GANGSWAP_VERSIONS.testnet.WBNB
  const [tMulti] = GANGSWAP_VERSIONS.testnet.MULTI
  const [mMulti] = GANGSWAP_VERSIONS.mainnet.MULTI
  const usdt = '0x55d398326f99059fF775485246999027B3197955'
  assert.equal(gangSwapVersion(testnet, gang.migrator, GANG_QUOTE.testnet).router, gang.router)
  assert.equal(gangSwapVersion(testnet, wbnb.migrator, testnet.wbnb).router, wbnb.router)
  assert.equal(gangSwapVersion(testnet, tMulti.migrator, usdt).version, 'v3')
  assert.equal(gangSwapVersion(mainnet, mMulti.migrator, usdt).version, 'v3')
  assert.equal(gangSwapVersion(mainnet, mMulti.migrator, GANG_QUOTE.mainnet).version, 'v3')
  assert.throws(() => gangSwapVersion(testnet, gang.migrator, testnet.wbnb), /unknown GangSwap version/)
  assert.throws(() => gangSwapVersion(testnet, wbnb.migrator, GANG_QUOTE.testnet), /unknown GangSwap version/)
  assert.throws(() => gangSwapVersion(mainnet, mMulti.migrator, mainnet.wbnb), /unknown GangSwap version/)
  assert.throws(() => gangSwapVersion(testnet, gang.migrator, usdt), /unknown GangSwap version/)
  assert.deepEqual(GANGSWAP_VERSIONS.mainnet.GANG.map((v) => v.migrator), ['0x9BaFDE820C834bc5EccF7E98345e9DeBd87D3C5C'])
  assert.deepEqual(GANGSWAP_VERSIONS.mainnet.MULTI.map((v) => v.migrator), ['0x1C8F7C998d6908B6DC6bDFA8cd73420E5d21D70C'])
  const closed = { ...mainnet, read: async (_at, _abi, fn) => ({ gangSwapMigratorFor: zeroAddress })[fn] }
  assert.match((await gangSwapSupport(closed, GANG_QUOTE.mainnet)).why, /not open on mainnet/)
  assert.match((await gangSwapSupport(closed, usdt)).why, /not open on mainnet/)
  const [mainGang] = GANGSWAP_VERSIONS.mainnet.GANG
  const live = (migrator) => ({ ...mainnet, read: async (_at, _abi, fn) => ({ gangSwapMigratorFor: migrator, gangSwapMigratorOf: zeroAddress, quoteRegistry: mainnet.pad, graduationAmount: 11450000n * 10n ** 18n })[fn] })
  const open = await gangSwapSupport(live(mainGang.migrator), GANG_QUOTE.mainnet)
  assert.equal(open.open, true, JSON.stringify(open))
  assert.match((await gangSwapSupport(live(gang.migrator), GANG_QUOTE.mainnet)).why, /version changed/)
  // Multi-quote v3 does not require a fixed graduationAmount in QuoteRegistry
  const multiReads = []
  const multiCtx = { ...mainnet, read: async (_at, _abi, fn, args) => {
    multiReads.push([fn, args])
    return { gangSwapMigratorFor: mMulti.migrator, gangSwapMigratorOf: zeroAddress }[fn]
  } }
  assert.deepEqual(await gangSwapSupport(multiCtx, usdt), { open: true, migrator: mMulti.migrator })
  assert.deepEqual(multiReads, [['gangSwapMigratorFor', [usdt]], ['gangSwapMigratorOf', [zeroAddress]]])
  const reads = []
  const ctx = { ...testnet, read: async (_at, _abi, fn, args) => {
    reads.push([fn, args])
    return { gangSwapMigratorFor: gang.migrator, gangSwapMigratorOf: zeroAddress, quoteRegistry: testnet.pad, graduationAmount: 1n }[fn]
  } }
  assert.deepEqual(await gangSwapSupport(ctx, GANG_QUOTE.testnet), { open: true, migrator: gang.migrator })
  assert.deepEqual(reads, [['gangSwapMigratorFor', [GANG_QUOTE.testnet]], ['gangSwapMigratorOf', [zeroAddress]], ['quoteRegistry', undefined], ['graduationAmount', [GANG_QUOTE.testnet]]])
})

test('Multi-quote GangSwap v3: router WETH=WBNB verification, 6-tuple boost, fee window, and events', async () => {
  const mainnet = { ...padNets('v3').mainnet, gen: PAD3_GEN }
  const [mMulti] = GANGSWAP_VERSIONS.mainnet.MULTI
  const quote = '0x55d398326f99059fF775485246999027B3197955'
  const token = '0x111111111111111111111111111111111111abcd'
  const pair = '0x2222222222222222222222222222222222222222'
  const hash2 = '0x7d0ae8a9907b33dcd44d9c41729c9d2921dab9e5a948210209b1e2a61646904c'
  const routerCode = deployedV3(mMulti.factory, mainnet.wbnb, mMulti.sites)
  const E18 = 10n ** 18n
  const ctx = {
    ...mainnet,
    client: {
      getCode: async ({ address }) => (address.toLowerCase() === mMulti.router.toLowerCase() ? routerCode : '0x'),
      getBlock: async () => ({ timestamp: 2_000_000_100n }),
    },
    read: async (address, _abi, fn) => {
      const a = address.toLowerCase()
      if (fn === 'gangSwapMigratorOf') return mMulti.migrator
      if (fn === 'factory' && a === mMulti.migrator.toLowerCase()) return mMulti.factory
      if (fn === 'boost' && a === mMulti.migrator.toLowerCase()) return mMulti.boost
      if (fn === 'fees' && a === mMulti.factory.toLowerCase()) return mMulti.fees
      if (fn === 'INIT_CODE_PAIR_HASH') return hash2
      if (fn === 'getPair') return pair
      if (fn === 'factory' && a === mMulti.router.toLowerCase()) return mMulti.factory
      if (fn === 'WETH' && a === mMulti.router.toLowerCase()) return mainnet.wbnb
      if (fn === 'factory' && a === pair.toLowerCase()) return mMulti.factory
      if (fn === 'token0') return token
      if (fn === 'getReserves') return [500_000_000n * E18, 20_000n * E18, 0]
      if (fn === 'realQuoteReserve') return 5_000n * E18
      if (fn === 'virtualReserve') return 15_000n * E18
      if (fn === 'feeAccrued') return 100n * E18
      if (fn === 'boosts') return [pair, 2_000_000_000n, false, quote, 2_000n * E18, 0n]
      if (fn === 'nextStep') return [0n, false]
      if (fn === 'windowClosed') return false
      if (fn === 'CREATOR_BPS') return 7000n
      if (fn === 'creatorFeeOf') return 0n
      if (fn === 'symbol') return 'USDT'
      throw new Error(`unexpected read ${a}.${fn}`)
    },
  }
  assert.equal((await checkRouter(ctx, token, pair, quote)).toLowerCase(), mMulti.router.toLowerCase())
  const view = await gangSwapView(ctx, token, { graduated: true, pair, quote, quoteSymbol: 'USDT' })
  assert.equal(view.version, 'v3')
  assert.equal(view.quote, 'USDT')
  assert.equal(view.router.toLowerCase(), mMulti.router.toLowerCase())
  assert.equal(view.liquidity.realQuote, '5000')
  assert.equal(view.buyBack.totalQuote, '2000')
  assert.equal(view.buyBack.finished, true)
  assert.equal(view.feeWindow.state, 'awaiting-collection')
  const fee = await gangSwapFeeOf(ctx, token, pair, quote)
  assert.equal(fee.version, 'v3')
  assert.equal(fee.quoteSymbol, 'USDT')
  assert.equal(fee.sharePct, 0)
  assert.equal(fee.feeWindow.state, 'awaiting-collection')
  // v3 Fees & Boost event decoding
  const feesCollectedLog = {
    address: mMulti.fees,
    topics: encodeEventTopics({ abi: GANGSWAP_V3_FEES_ABI, eventName: 'FeesCollected', args: { pair, token, quote } }),
    data: encodeAbiParameters([{ type: 'uint256' }, { type: 'uint256' }], [10n * E18, 7n * E18]),
  }
  const claimedLog = {
    address: mMulti.fees,
    topics: encodeEventTopics({ abi: GANGSWAP_V3_FEES_ABI, eventName: 'CreatorFeeClaimed', args: { token, creator: pair } }),
    data: encodeAbiParameters([{ type: 'address' }, { type: 'address' }, { type: 'uint256' }], [pair, quote, 7n * E18]),
  }
  const decoded = decodeLogs([feesCollectedLog, claimedLog], GANGSWAP_EVENT_ABIS)
  assert.equal(decoded.length, 2)
  assert.equal(decoded[0].event, 'FeesCollected')
  assert.equal(decoded[0].quote.toLowerCase(), quote.toLowerCase())
  assert.equal(decoded[1].event, 'CreatorFeeClaimed')
  assert.equal(decoded[1].quote.toLowerCase(), quote.toLowerCase())
  // venueRefusal allows arbitrary 0x --quote with optional --ref-pool, refuses zeroAddress and --ref-pool with WBNB
  const f = (o) => ({ opt: (n, d) => o[n] ?? d, flag: (n) => Object.hasOwn(o, n) })
  assert.equal(venueRefusal({ ...f({ venue: 'gangswap', quote, 'ref-pool': pair }), testnet: false }), null)
  assert.match(venueRefusal({ ...f({ venue: 'gangswap', quote: zeroAddress }), testnet: false }).error, /--quote can't go/)
  assert.match(venueRefusal({ ...f({ venue: 'gangswap', 'ref-pool': pair }), testnet: false }).error, /WBNB GangSwap uses no reference pool/)
})

test('BSC testnet GANG GangSwap smoke (read only)', { skip: process.env.GANG_GANGSWAP_TESTNET_SMOKE !== '1', timeout: 180_000 }, async () => {
  const token = '0xff7c656446181334630dcf443991f805a486abcd'
  const cli = fileURLToPath(new URL('../src/index.js', import.meta.url))
  const env = { ...process.env, GANG_TELEMETRY: '0', GANG_UPDATE_CHECK: '0' }
  const run = async (verb, args = []) => {
    const { stdout } = await promisify(execFile)(process.execPath, [cli, verb, '--token', token, '--testnet', ...args], { env, timeout: 170_000 })
    const result = JSON.parse(stdout)
    assert.equal(result.success, true, stdout)
    assert.equal(result.kind, 'gangswap')
    assert.equal(result.tx, undefined)
    return result
  }
  const info = await run('info')
  const [status, quote] = await Promise.all([run('status', ['--from', info.creator]), run('quote', ['--amount', '1'])])
  assert.equal(info.quote.toLowerCase(), GANG_QUOTE.testnet)
  assert.equal(status.quoteAddress.toLowerCase(), GANG_QUOTE.testnet)
  assert.equal(info.quoteSymbol, status.quote)
  assert.equal(status.gangSwap.quote, status.quote)
  assert.equal(quote.quote, status.quote)
  assert.match(info.gangSwap.warning, /PancakeSwap pool/)
  assert.equal(status.graduationAt, info.graduationAt)
  assert.equal(status.graduationTargetBnb, info.graduationTargetBnb)
  assert.equal(quote.router.toLowerCase(), GANGSWAP_VERSIONS.testnet.GANG[0].router)
  assert.equal(quote.pair.toLowerCase(), '0x6e152ffa646bb67b7a2f9e97a6a790da8b4154a2')
  assert.ok(Number(quote.tokensOut) > 0)
})

test('BSC testnet Multi-Quote GangSwap v3 smoke (read only)', { skip: process.env.GANG_GANGSWAP_TESTNET_SMOKE !== '1', timeout: 180_000 }, async () => {
  const token = '0xF12d1EA5d41b525a5bFE9f7B77a19CC566d7AbCd'
  const quoteAddr = '0x70c10ea935b6c2816e8c2ccf53f4ce10cab1679c'
  const cli = fileURLToPath(new URL('../src/index.js', import.meta.url))
  const env = { ...process.env, GANG_TELEMETRY: '0', GANG_UPDATE_CHECK: '0' }
  const run = async (verb, args = []) => {
    const { stdout } = await promisify(execFile)(process.execPath, [cli, verb, '--token', token, '--testnet', ...args], { env, timeout: 170_000 })
    const result = JSON.parse(stdout)
    assert.equal(result.success, true, stdout)
    assert.equal(result.kind, 'gangswap')
    assert.equal(result.tx, undefined)
    return result
  }
  const info = await run('info')
  const [status, quote] = await Promise.all([run('status', ['--from', info.creator]), run('quote', ['--amount', '1'])])
  assert.equal(info.quote.toLowerCase(), quoteAddr)
  assert.equal(info.gangSwap.version, 'v3')
  assert.equal(status.gangSwap.version, 'v3')
  assert.equal(quote.router.toLowerCase(), GANGSWAP_VERSIONS.testnet.MULTI[0].router.toLowerCase())
  assert.equal(quote.pair.toLowerCase(), '0x5839a1c08258ac63181909adf172c69755e22922')
  assert.ok(Number(quote.tokensOut) > 0)
})
