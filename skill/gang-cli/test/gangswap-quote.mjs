import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import test from 'node:test'
import { zeroAddress } from 'viem'
import { GANG_QUOTE, PAD3_GEN, padNets } from '../src/gangpad.js'
import { GANGSWAP_VERSIONS, gangSwapSupport, gangSwapVersion } from '../src/gangswap.js'

test('GangSwap deployments are scoped to the network and quote', async () => {
  const testnet = { ...padNets('v3').testnet, gen: PAD3_GEN }
  const mainnet = { ...padNets('v3').mainnet, gen: PAD3_GEN }
  const [gang] = GANGSWAP_VERSIONS.testnet.GANG
  const [wbnb] = GANGSWAP_VERSIONS.testnet.WBNB
  assert.equal(gangSwapVersion(testnet, gang.migrator, GANG_QUOTE.testnet).router, gang.router)
  assert.equal(gangSwapVersion(testnet, wbnb.migrator, testnet.wbnb).router, wbnb.router)
  assert.throws(() => gangSwapVersion(testnet, gang.migrator, testnet.wbnb), /unknown GangSwap version/)
  assert.throws(() => gangSwapVersion(testnet, wbnb.migrator, GANG_QUOTE.testnet), /unknown GangSwap version/)
  assert.deepEqual(GANGSWAP_VERSIONS.mainnet.GANG.map((v) => v.migrator), ['0x9BaFDE820C834bc5EccF7E98345e9DeBd87D3C5C'])
  const closed = { ...mainnet, read: async (_at, _abi, fn) => ({ gangSwapMigratorFor: zeroAddress })[fn] }
  assert.match((await gangSwapSupport(closed, GANG_QUOTE.mainnet)).why, /not open on mainnet/)
  const [mainGang] = GANGSWAP_VERSIONS.mainnet.GANG
  const live = (migrator) => ({ ...mainnet, read: async (_at, _abi, fn) => ({ gangSwapMigratorFor: migrator, gangSwapMigratorOf: zeroAddress, quoteRegistry: mainnet.pad, graduationAmount: 11450000n * 10n ** 18n })[fn] })
  const open = await gangSwapSupport(live(mainGang.migrator), GANG_QUOTE.mainnet)
  assert.equal(open.open, true, JSON.stringify(open))
  assert.match((await gangSwapSupport(live(gang.migrator), GANG_QUOTE.mainnet)).why, /version changed/)
  const reads = []
  const ctx = { ...testnet, read: async (_at, _abi, fn, args) => {
    reads.push([fn, args])
    return { gangSwapMigratorFor: gang.migrator, gangSwapMigratorOf: zeroAddress, quoteRegistry: testnet.pad, graduationAmount: 1n }[fn]
  } }
  assert.deepEqual(await gangSwapSupport(ctx, GANG_QUOTE.testnet), { open: true, migrator: gang.migrator })
  assert.deepEqual(reads, [['gangSwapMigratorFor', [GANG_QUOTE.testnet]], ['gangSwapMigratorOf', [zeroAddress]], ['quoteRegistry', undefined], ['graduationAmount', [GANG_QUOTE.testnet]]])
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
