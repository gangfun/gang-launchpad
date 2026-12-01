import test from 'node:test'
import assert from 'node:assert/strict'
import { encodeFunctionData } from 'viem'
import { ARENA_ABI, ARENA_ERRORS, ARENA_STATES } from '../src/arena.js'

test('ARENA_ABI encodes exact selectors matching IGangArena.sol', () => {
  const tok = '0x111111111111111111111111111111111111abcd'
  const user = '0x2222222222222222222222222222222222222222'
  assert.equal(encodeFunctionData({ abi: ARENA_ABI, functionName: 'arenaCount', args: [] }), '0x74b06938')
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'getArena', args: [1n] }).startsWith('0x6da9bc5a'))
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'getArenaSides', args: [1n] }).startsWith('0x67262ea6'))
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'canSettleArena', args: [1n] }).startsWith('0x4e6e8cf9'))
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'settleArena', args: [1n] }).startsWith('0x231b510e'))
  assert.ok(encodeFunctionData({ abi: ARENA_ABI, functionName: 'claimLoserRefund', args: [tok] }).startsWith('0x0dd65f84'))
  assert.ok(
    encodeFunctionData({ abi: ARENA_ABI, functionName: 'previewLoserRefund', args: [tok, user] }).startsWith('0x3e3552dc'),
  )
  assert.deepEqual(ARENA_STATES, ['NONE', 'ACTIVE', 'SETTLED'])
  assert.ok(ARENA_ERRORS.includes('error ArenaEnded()'))
  assert.ok(ARENA_ERRORS.includes('error NotSettledLoser()'))
})
