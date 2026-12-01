import test from 'node:test'
import assert from 'node:assert/strict'
import { encodeFunctionData } from 'viem'
import {
  CLAIM_FACTORY_KEEPER_ABI,
  CLAIM_MODULE_KEEPER_ABI,
  PAD3_KEEPER_ABI,
  PREGATE_KEEPER_ABI,
} from '../src/abi.js'
import { computeMinOut, runKeeperPass } from '../src/tasks.js'

const PAD3 = '0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29'
const VAULT = '0x1111111111111111111111111111111111111111'
const FACTORY = '0x2222222222222222222222222222222222222222'
const TOK_EXEC = '0x3333333333333333333333333333333333333333'
const TOK_FLIP = '0x4444444444444444444444444444444444444444'
const CLAIM_MOD_DUE = '0x5555555555555555555555555555555555555555'
const CLAIM_MOD_IDLE = '0x6666666666666666666666666666666666666666'
const KEEPER_ACCT = { address: '0x7777777777777777777777777777777777777777' }

test('keeper ABIs match expected on-chain selectors and computeMinOut applies slippage bounds', () => {
  assert.equal(encodeFunctionData({ abi: PAD3_KEEPER_ABI, functionName: 'arenaCount' }), '0x74b06938')
  assert.ok(encodeFunctionData({ abi: PAD3_KEEPER_ABI, functionName: 'canSettleArena', args: [1n] }).startsWith('0x4e6e8cf9'))
  assert.ok(encodeFunctionData({ abi: PAD3_KEEPER_ABI, functionName: 'settleArena', args: [1n] }).startsWith('0x231b510e'))
  assert.ok(encodeFunctionData({ abi: PREGATE_KEEPER_ABI, functionName: 'execute', args: [TOK_EXEC, 100n] }).startsWith('0x'))
  assert.ok(encodeFunctionData({ abi: CLAIM_FACTORY_KEEPER_ABI, functionName: 'modules' }).startsWith('0x'))
  assert.ok(encodeFunctionData({ abi: CLAIM_MODULE_KEEPER_ABI, functionName: 'work', args: [1n] }).startsWith('0x'))

  assert.equal(computeMinOut(10_000n, 100), 9_900n)
  assert.equal(computeMinOut(1_000_000n, 0), 1_000_000n)
  assert.throws(() => computeMinOut(10_000n, 2_500), /0\.\.2000/)
})

test('runKeeperPass handles Arena settle, PreGate execute + refund-flip, and ClaimModule work in dry-run and broadcast', async () => {
  const sent = []
  const mockClient = {
    async readContract({ address, functionName, args = [] }) {
      if (address === PAD3 && functionName === 'arenaCount') return 2n
      if (address === PAD3 && functionName === 'canSettleArena') return args[0] === 2n
      if (address === PAD3 && functionName === 'tokenCount') return 2n
      if (address === PAD3 && functionName === 'allTokens') return args[0] === 1n ? TOK_EXEC : TOK_FLIP
      if (address === PAD3 && functionName === 'tryBuy') {
        return [PAD3, PAD3, 500_000n, 100n, 1n, 100n, 0n, 100n]
      }
      if (address === VAULT && functionName === 'canExecute') return args[0] === TOK_EXEC
      if (address === VAULT && functionName === 'needsRefundFlip') return args[0] === TOK_FLIP
      if (address === VAULT && functionName === 'pools') {
        return [1, PAD3, 1700000000, 3, 2_000_000_000_000_000_000n, 0n, 0n, 0n, 0n]
      }
      if (address === FACTORY && functionName === 'modules') return [CLAIM_MOD_DUE, CLAIM_MOD_IDLE]
      if (address === CLAIM_MOD_DUE && functionName === 'previewWork') return [true, 12_345n]
      if (address === CLAIM_MOD_IDLE && functionName === 'previewWork') return [false, 0n]
      throw new Error(`unexpected readContract ${address}.${functionName}`)
    },
    async simulateContract({ address, functionName, args }) {
      return { request: { address, functionName, args } }
    },
    async waitForTransactionReceipt({ hash }) {
      return { status: 'success', transactionHash: hash }
    },
  }
  const mockWallet = {
    async writeContract(req) {
      sent.push(req)
      return `0x${String(sent.length).padStart(64, '0')}`
    },
  }

  const baseCfg = {
    pad3: PAD3,
    preGateVault: VAULT,
    claimFactory: FACTORY,
    preGateTokens: [],
    arenaLookback: 10,
    preGateLookback: 10,
    preGateSlippageBps: 100,
    broadcast: false,
  }

  // 1) Dry-run sends 0 txs but reports all 4 due actions (1 arena + 2 pregate + 1 claim)
  const dry = await runKeeperPass({ client: mockClient, walletClient: mockWallet, account: KEEPER_ACCT, config: baseCfg, log: () => {} })
  assert.equal(sent.length, 0)
  assert.equal(dry.arena.actions.length, 1)
  assert.equal(dry.arena.actions[0].arenaId, 2)
  assert.equal(dry.pregate.actions.length, 2)
  assert.equal(dry.pregate.actions[0].minTokensOut, '495000') // 500_000 * 99%
  assert.equal(dry.pregate.actions[1].refundFlip, true)
  assert.equal(dry.pregate.actions[1].minTokensOut, '0')
  assert.equal(dry.claim.actions.length, 1)
  assert.equal(dry.claim.actions[0].minOut, '12345')

  // 2) Broadcast mode simulates & sends all 4 transactions with exact arguments
  const live = await runKeeperPass({
    client: mockClient,
    walletClient: mockWallet,
    account: KEEPER_ACCT,
    config: { ...baseCfg, broadcast: true },
    log: () => {},
  })
  assert.equal(sent.length, 4)
  assert.deepEqual(sent[0], { address: PAD3, functionName: 'settleArena', args: [2n] })
  assert.deepEqual(sent[1], { address: VAULT, functionName: 'execute', args: [TOK_EXEC, 495_000n] })
  assert.deepEqual(sent[2], { address: VAULT, functionName: 'execute', args: [TOK_FLIP, 0n] })
  assert.deepEqual(sent[3], { address: CLAIM_MOD_DUE, functionName: 'work', args: [12_345n] })
  assert.equal(live.arena.errors.length + live.pregate.errors.length + live.claim.errors.length, 0)
})

test('tokenCache avoids repeat allTokens reads, lookback=0 skips scan, and claimFactory errors are isolated', async () => {
  let allTokensCalls = 0
  const mockClient = {
    async readContract({ address, functionName, args = [] }) {
      if (address === PAD3 && functionName === 'arenaCount') return 0n
      if (address === PAD3 && functionName === 'tokenCount') return 2n
      if (address === PAD3 && functionName === 'allTokens') {
        allTokensCalls++
        return args[0] === 1n ? TOK_EXEC : TOK_FLIP
      }
      if (address === VAULT && (functionName === 'canExecute' || functionName === 'needsRefundFlip')) return false
      if (address === FACTORY && functionName === 'modules') throw new Error('rpc timeout')
      throw new Error(`unexpected ${address}.${functionName}`)
    },
  }

  const tokenCache = new Map()
  const cfg = {
    pad3: PAD3,
    preGateVault: VAULT,
    claimFactory: FACTORY,
    preGateTokens: [],
    arenaLookback: 0,
    preGateLookback: 2,
    preGateSlippageBps: 100,
    broadcast: false,
  }

  const first = await runKeeperPass({ client: mockClient, config: cfg, tokenCache, log: () => {} })
  assert.equal(allTokensCalls, 2)
  assert.equal(first.claim.errors.length, 1)
  assert.match(first.claim.errors[0].error, /rpc timeout/)

  // Second pass reuses tokenCache (0 extra allTokens calls)
  await runKeeperPass({ client: mockClient, config: cfg, tokenCache, log: () => {} })
  assert.equal(allTokensCalls, 2)

  // lookback=0 checks only explicit extraTokens
  const zeroLb = await runKeeperPass({
    client: mockClient,
    config: { ...cfg, preGateLookback: 0, preGateTokens: [TOK_EXEC] },
    tokenCache: new Map(),
    log: () => {},
  })
  assert.equal(zeroLb.pregate.checked, 1)
  assert.equal(allTokensCalls, 2)
})
