import test from 'node:test'
import assert from 'node:assert/strict'
import { encodeFunctionData, parseEther } from 'viem'
import { PREGATE_ABI, PREGATE_ERRORS, PREGATE_STATES, preGateVaultAddress } from '../src/pregate.js'

test('PREGATE_ABI encodes exact selectors matching GangPreGateVault.sol', () => {
  const tok = '0x111111111111111111111111111111111111abcd'
  assert.ok(encodeFunctionData({ abi: PREGATE_ABI, functionName: 'depositBnb', args: [tok] }).startsWith('0x4aa6e1c1'))
  assert.ok(encodeFunctionData({ abi: PREGATE_ABI, functionName: 'cancel', args: [tok] }).startsWith('0x4c33fe94'))
  assert.ok(encodeFunctionData({ abi: PREGATE_ABI, functionName: 'execute', args: [tok, 0n] }).startsWith('0x3b89bb86'))
  const execMinOut = encodeFunctionData({ abi: PREGATE_ABI, functionName: 'execute', args: [tok, parseEther('12345')] })
  assert.ok(execMinOut.startsWith('0x3b89bb86'))
  assert.equal(execMinOut.length, 2 + 8 + 64 * 2)
  assert.ok(encodeFunctionData({ abi: PREGATE_ABI, functionName: 'claimTokens', args: [tok] }).startsWith('0xdf8de3e7'))
  assert.ok(
    encodeFunctionData({ abi: PREGATE_ABI, functionName: 'exitOnCurve', args: [tok, parseEther('1'), 0n] }).startsWith('0x622653b5'),
  )
  assert.ok(encodeFunctionData({ abi: PREGATE_ABI, functionName: 'keeper', args: [] }).length === 10)
  assert.ok(encodeFunctionData({ abi: PREGATE_ABI, functionName: 'KEEPER_PRIORITY', args: [] }).length === 10)
  assert.ok(encodeFunctionData({ abi: PREGATE_ABI, functionName: 'needsRefundFlip', args: [tok] }).length === 2 + 8 + 64)
  assert.ok(PREGATE_ERRORS.includes('error KeeperWindow()'))
  assert.deepEqual(PREGATE_STATES, ['IDLE', 'QUEUING', 'EXECUTED', 'REFUND_ONLY'])
})

test('preGateVaultAddress reads env overrides cleanly', () => {
  const prev = process.env.GANG_PREGATE_VAULT
  try {
    process.env.GANG_PREGATE_VAULT = '0x2222222222222222222222222222222222222222'
    assert.equal(preGateVaultAddress(false), '0x2222222222222222222222222222222222222222')
    process.env.GANG_PREGATE_VAULT = 'not-an-address'
    assert.equal(preGateVaultAddress(false), null)
  } finally {
    if (prev === undefined) delete process.env.GANG_PREGATE_VAULT
    else process.env.GANG_PREGATE_VAULT = prev
  }
})
