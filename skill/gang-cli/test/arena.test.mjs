import test from 'node:test'
import assert from 'node:assert/strict'
import { encodeFunctionData, parseEther } from 'viem'
import { ARENA_ABI, ARENA_ERRORS, ARENA_STATES, parseArenaCreateSpec } from '../src/arena.js'

test('ARENA_ABI encodes exact selectors matching IGangArena.sol', () => {
  const tok = '0x111111111111111111111111111111111111abcd'
  const user = '0x2222222222222222222222222222222222222222'
  assert.equal(encodeFunctionData({ abi: ARENA_ABI, functionName: 'arenaCount', args: [] }), '0x74b06938')
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'getArena', args: [1n] }).startsWith('0x6da9bc5a'))
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'getArenaSides', args: [1n] }).startsWith('0x67262ea6'))
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'canSettleArena', args: [1n] }).startsWith('0x4e6e8cf9'))
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'scheduleArenaEnd', args: [1n, 300] }).startsWith('0xe7ed810d'))
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'settleArena', args: [1n] }).startsWith('0x231b510e'))
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'claimLoserRefund', args: [tok] }).startsWith('0x0dd65f84'))
  assert.ok(
    encodeFunctionData({ abi: ARENA_ABI, functionName: 'previewLoserRefund', args: [tok, user] }).startsWith('0x3e3552dc'),
  )
  assert.deepEqual(ARENA_STATES, ['NONE', 'ACTIVE', 'SETTLED'])
  assert.ok(ARENA_ERRORS.includes('error ArenaEnded()'))
  assert.ok(ARENA_ERRORS.includes('error NotSettledLoser()'))
})

test('parseArenaCreateSpec validates all on-chain Pad3ArenaModule bounds and encodes createArena', () => {
  const ok = parseArenaCreateSpec({
    sidesRaw: 'DeepSeek Red:DSR:0x1111111111111111111111111111111111111111,Claude Blue:CLB',
    grad: '6',
    durationMin: '120',
    agentWindowMin: '5',
    deserterBps: '200',
    taxBps: '200',
    seedBnb: '0.4',
  })
  assert.equal(ok.error, undefined)
  assert.equal(ok.sides.length, 2)
  assert.equal(ok.sides[0].symbol, 'DSR')
  assert.equal(ok.params.gradBnb, parseEther('6'))
  assert.equal(ok.params.duration, 7200)
  assert.equal(ok.params.seedAmount, parseEther('0.4'))

  const encoded = encodeFunctionData({ abi: ARENA_ABI, functionName: 'createArena', args: [ok.sides, ok.params] })
  assert.ok(encoded.startsWith('0x') && encoded.length > 10)

  // Default duration is 0 (open-ended campaign mode, no fixed timer)
  const openEnded = parseArenaCreateSpec({ sidesRaw: 'Red:RED,Blue:BLU', agentWindowMin: '10' })
  assert.equal(openEnded.error, undefined)
  assert.equal(openEnded.params.duration, 0)

  // Reject invalid bounds matching Pad3ArenaModule.sol
  assert.match(parseArenaCreateSpec({ sidesRaw: 'OnlyOne:ONE' }).error, /2 to 4/)
  assert.match(parseArenaCreateSpec({ sidesRaw: 'A:A,B:B', durationMin: '30', agentWindowMin: '30' }).error, /< --duration/)
  assert.match(parseArenaCreateSpec({ sidesRaw: 'A:A,B:B', seedBnb: '0.000000000000000003' }).error, /divide evenly/)
  assert.match(parseArenaCreateSpec({ sidesRaw: 'A:A,B:B', taxBps: '50' }).error, /100 and 500/)
  assert.match(parseArenaCreateSpec({ sidesRaw: 'A:A,B:B', grad: '10' }).error, /6, 9, 12, or 15/)
})
