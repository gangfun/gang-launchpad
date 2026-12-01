import test from 'node:test'
import assert from 'node:assert/strict'
import { keccak256, toHex, zeroAddress } from 'viem'
import { CLAIM_FLAGS, normalizeClaimTarget, parseClaimSpec } from '../src/claimbounty.js'
import { CREATE_ACCEPTS, unknownFlagError } from '../src/flags.js'
import { isLaunch } from '../src/launch.js'

test('CLAIM_FLAGS are accepted by CREATE_ACCEPTS and trigger isLaunch for v3', () => {
  for (const f of CLAIM_FLAGS) {
    assert.ok(CREATE_ACCEPTS.has(f), `CREATE_ACCEPTS missing --${f}`)
  }
  const err = unknownFlagError(
    ['create', '--name', 'Claw', '--symbol', 'CLAW', '--buy-tax', '3', '--sell-tax', '3',
      '--claim-platform', 'github', '--claim-target', 'openclaw/openclaw', '--claim-days', '7', '--claim-creator-bps', '0'],
    CREATE_ACCEPTS,
    'gang create',
  )
  assert.equal(err, null)

  assert.equal(isLaunch('v3', (f) => f === 'claim-platform'), true)
  assert.equal(isLaunch('v3', (f) => f === 'claim-target'), true)
  assert.equal(isLaunch('fair', (f) => f === 'claim-platform'), false)
})

test('normalizeClaimTarget computes exact on-chain targetIdHash for X, GitHub, and Binance Square', () => {
  const gh = normalizeClaimTarget('github', 'https://github.com/OpenClaw/OpenClaw.git')
  assert.equal(gh.platformId, 2)
  assert.equal(gh.normalized, 'openclaw/openclaw')
  assert.equal(gh.targetIdHash, keccak256(toHex('2:openclaw/openclaw')))
  assert.equal(gh.claimUrl, 'https://gang.fun/claim/github/openclaw/openclaw')

  const x = normalizeClaimTarget('x', '@Alice_AI')
  assert.equal(x.platformId, 1)
  assert.equal(x.normalized, 'alice_ai')
  assert.equal(x.targetIdHash, keccak256(toHex('1:alice_ai')))

  const sq = normalizeClaimTarget('square', '@BNB_KOL.1')
  assert.equal(sq.platformId, 3)
  assert.equal(sq.normalized, 'bnb_kol.1')
  assert.equal(sq.targetIdHash, keccak256(toHex('3:bnb_kol.1')))

  assert.ok(normalizeClaimTarget('discord', 'foo').error)
  assert.ok(normalizeClaimTarget('github', 'a/b/c').error)
})

test('parseClaimSpec enforces creatorBps <= 2000 (default 0) and claimDays in [3, 30]', () => {
  const ok = parseClaimSpec({ platform: 'github', target: 'openclaw/openclaw' })
  assert.equal(ok.error, undefined)
  assert.equal(ok.claimDays, 7)
  assert.equal(ok.claimDuration, BigInt(7 * 86_400))
  assert.equal(ok.creatorBps, 0)
  assert.equal(ok.payee, zeroAddress)

  assert.ok(parseClaimSpec({ platform: 'github', target: 'openclaw/openclaw', days: '2' }).error)
  assert.ok(parseClaimSpec({ platform: 'github', target: 'openclaw/openclaw', days: '31' }).error)
  assert.ok(parseClaimSpec({ platform: 'github', target: 'openclaw/openclaw', creatorBps: '2001' }).error)
  assert.ok(parseClaimSpec({ platform: 'github', target: 'openclaw/openclaw', payee: 'not-an-address' }).error)

  const custom = parseClaimSpec({
    platform: 'x',
    target: '@alice_ai',
    days: '14',
    creatorBps: '1500',
    payee: '0x1111111111111111111111111111111111111111',
  })
  assert.equal(custom.error, undefined)
  assert.equal(custom.claimDays, 14)
  assert.equal(custom.creatorBps, 1500)
})
