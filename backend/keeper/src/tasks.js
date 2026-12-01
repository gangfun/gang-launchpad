import { getAddress, isAddress, zeroAddress } from 'viem'
import {
  CLAIM_FACTORY_KEEPER_ABI,
  CLAIM_MODULE_KEEPER_ABI,
  PAD3_KEEPER_ABI,
  PREGATE_KEEPER_ABI,
} from './abi.js'

const BPS = 10_000n
const READ_CONCURRENCY = 10

export function computeMinOut(estimatedAmount, slippageBps = 100) {
  const est = BigInt(estimatedAmount ?? 0n)
  const slip = Number(slippageBps)
  if (!Number.isInteger(slip) || slip < 0 || slip > 2_000) {
    throw new Error(`slippageBps must be an integer in 0..2000 (got ${slippageBps})`)
  }
  if (est <= 0n) return 0n
  return (est * (BPS - BigInt(slip))) / BPS
}

function normalizeLookback(val, fallback) {
  if (val === undefined || val === null || val === '') return fallback
  const n = Number(val)
  return Number.isInteger(n) && n >= 0 ? n : fallback
}

async function mapConcurrent(items, concurrency, fn) {
  const results = new Array(items.length)
  let next = 0
  const workers = Array.from({ length: Math.min(concurrency, items.length) }, async () => {
    while (next < items.length) {
      const idx = next++
      results[idx] = await fn(items[idx], idx)
    }
  })
  await Promise.all(workers)
  return results
}

async function execOrDryRun({ client, walletClient, account, broadcast, address, abi, functionName, args, label, log }) {
  if (!broadcast) {
    log(`[dry-run] would call ${label}`)
    return { status: 'dry-run', label }
  }
  if (!walletClient || !account) {
    throw new Error('broadcast enabled but walletClient/account missing')
  }
  const { request } = await client.simulateContract({
    account,
    address,
    abi,
    functionName,
    args,
  })
  const hash = await walletClient.writeContract(request)
  if (typeof client.waitForTransactionReceipt === 'function') {
    await client.waitForTransactionReceipt({ hash })
  }
  log(`[sent] ${label} tx=${hash}`)
  return { status: 'sent', label, hash }
}

/**
 * Task 1: AI Arena (`Pad3ArenaModule` on `PAD3`) — settle any arena where `canSettleArena(id)` is true.
 */
export async function runArenaTask({ client, walletClient, account, pad3, lookback = 50, broadcast = false, log = console.log }) {
  if (!pad3 || !isAddress(pad3)) return { checked: 0, actions: [], errors: [] }
  const pad = getAddress(pad3)
  let total = 0
  try {
    total = Number(await client.readContract({ address: pad, abi: PAD3_KEEPER_ABI, functionName: 'arenaCount' }))
  } catch (err) {
    // Wave 1 pad without Pad3ArenaModule yet — skip cleanly
    log(`[arena] skipped (arenaCount unavailable: ${err?.shortMessage || err?.message || 'unsupported'})`)
    return { checked: 0, actions: [], errors: [] }
  }

  const maxScan = Math.min(total, normalizeLookback(lookback, 50))
  const ids = Array.from({ length: maxScan }, (_, i) => BigInt(total - i))
  const actions = []
  const errors = []

  const checks = await mapConcurrent(ids, READ_CONCURRENCY, async (id) => {
    try {
      const due = await client.readContract({
        address: pad,
        abi: PAD3_KEEPER_ABI,
        functionName: 'canSettleArena',
        args: [id],
      })
      return { id, due: Boolean(due), error: null }
    } catch (err) {
      return { id, due: false, error: err?.shortMessage || err?.message || String(err) }
    }
  })

  // Execute settlements sequentially so wallet nonces never collide
  for (const item of checks) {
    if (item.error) {
      log(`[arena] error arena #${item.id}: ${item.error}`)
      errors.push({ kind: 'arena', arenaId: Number(item.id), error: item.error })
      continue
    }
    if (!item.due) continue
    try {
      const res = await execOrDryRun({
        client,
        walletClient,
        account,
        broadcast,
        address: pad,
        abi: PAD3_KEEPER_ABI,
        functionName: 'settleArena',
        args: [item.id],
        label: `settleArena(${item.id})`,
        log,
      })
      actions.push({ kind: 'arena', arenaId: Number(item.id), ...res })
    } catch (err) {
      const msg = err?.shortMessage || err?.message || String(err)
      log(`[arena] error arena #${item.id}: ${msg}`)
      errors.push({ kind: 'arena', arenaId: Number(item.id), error: msg })
    }
  }
  return { checked: maxScan, actions, errors }
}

/**
 * Task 2: Glasshouse Pre-Gate (`GangPreGateVault`) — execute open queues with tight `tryBuy` slippage
 * (and flip expired/pre-graduated queues to REFUND_ONLY so depositors can cancel immediately).
 * Uses `tokenCache` (allTokens is append-only) + bounded concurrent reads to stay well under the 30s priority window.
 */
export async function runPreGateTask({
  client,
  walletClient,
  account,
  pad3,
  preGateVault,
  extraTokens = [],
  lookback = 100,
  slippageBps = 100,
  broadcast = false,
  tokenCache = new Map(),
  log = console.log,
}) {
  if (!preGateVault || !isAddress(preGateVault) || !pad3 || !isAddress(pad3)) {
    return { checked: 0, actions: [], errors: [] }
  }
  const pad = getAddress(pad3)
  const vault = getAddress(preGateVault)
  const seen = new Set()
  const candidates = []

  for (const raw of extraTokens) {
    if (raw && isAddress(raw)) {
      const a = getAddress(raw)
      if (!seen.has(a)) {
        seen.add(a)
        candidates.push(a)
      }
    }
  }

  const lb = normalizeLookback(lookback, 100)
  if (lb > 0) {
    try {
      const count = Number(await client.readContract({ address: pad, abi: PAD3_KEEPER_ABI, functionName: 'tokenCount' }))
      const maxScan = Math.min(count, lb)
      const indices = Array.from({ length: maxScan }, (_, i) => count - 1 - i)
      const fetched = await mapConcurrent(indices, READ_CONCURRENCY, async (idx) => {
        const cached = tokenCache.get(idx)
        if (cached) return cached
        const tok = getAddress(
          await client.readContract({ address: pad, abi: PAD3_KEEPER_ABI, functionName: 'allTokens', args: [BigInt(idx)] }),
        )
        tokenCache.set(idx, tok)
        return tok
      })
      for (const tok of fetched) {
        if (!seen.has(tok)) {
          seen.add(tok)
          candidates.push(tok)
        }
      }
    } catch (err) {
      log(`[pregate] token enumeration warning: ${err?.shortMessage || err?.message || String(err)}`)
    }
  }

  const actions = []
  const errors = []

  const probes = await mapConcurrent(candidates, READ_CONCURRENCY, async (token) => {
    try {
      const [canExec, refundFlip] = await Promise.all([
        client.readContract({ address: vault, abi: PREGATE_KEEPER_ABI, functionName: 'canExecute', args: [token] }),
        client.readContract({ address: vault, abi: PREGATE_KEEPER_ABI, functionName: 'needsRefundFlip', args: [token] }),
      ])
      return { token, canExec: Boolean(canExec), refundFlip: Boolean(refundFlip), error: null }
    } catch (err) {
      return { token, canExec: false, refundFlip: false, error: err?.shortMessage || err?.message || String(err) }
    }
  })

  for (const probe of probes) {
    const { token, canExec, refundFlip, error } = probe
    if (error) {
      log(`[pregate] error token ${token}: ${error}`)
      errors.push({ kind: 'pregate', token, error })
      continue
    }
    if (!canExec && !refundFlip) continue

    try {
      let minTokensOut = 0n
      if (!refundFlip) {
        const pool = await client.readContract({
          address: vault,
          abi: PREGATE_KEEPER_ABI,
          functionName: 'pools',
          args: [token],
        })
        const totalDeposited = BigInt(pool[4] ?? pool.totalDeposited ?? 0n)
        if (totalDeposited <= 0n) continue
        const quoteRes = await client.readContract({
          address: pad,
          abi: PAD3_KEEPER_ABI,
          functionName: 'tryBuy',
          args: [token, zeroAddress, 0n, totalDeposited],
        })
        const estimatedAmount = BigInt(quoteRes[2] ?? quoteRes.estimatedAmount ?? 0n)
        if (estimatedAmount <= 0n) {
          log(`[pregate] skipping ${token}: tryBuy returned 0 estimatedAmount (will retry next tick)`)
          continue
        }
        minTokensOut = computeMinOut(estimatedAmount, slippageBps)
      }

      const res = await execOrDryRun({
        client,
        walletClient,
        account,
        broadcast,
        address: vault,
        abi: PREGATE_KEEPER_ABI,
        functionName: 'execute',
        args: [token, minTokensOut],
        label: refundFlip
          ? `preGate.execute(${token}, 0) [refund-flip]`
          : `preGate.execute(${token}, minOut=${minTokensOut})`,
        log,
      })
      actions.push({ kind: 'pregate', token, refundFlip, minTokensOut: minTokensOut.toString(), ...res })
    } catch (err) {
      const msg = err?.shortMessage || err?.message || String(err)
      log(`[pregate] error token ${token}: ${msg}`)
      errors.push({ kind: 'pregate', token, error: msg })
    }
  }

  return { checked: candidates.length, actions, errors }
}

/**
 * Task 3: Claim-or-Burn (`GangClaimModuleFactory` + `GangClaimModule`) — discover all factory clones
 * and call `work(minOut)` whenever `previewWork()` reports `due == true`.
 */
export async function runClaimTask({ client, walletClient, account, claimFactory, broadcast = false, log = console.log }) {
  if (!claimFactory || !isAddress(claimFactory)) return { checked: 0, actions: [], errors: [] }
  const factory = getAddress(claimFactory)
  let modules
  try {
    modules = await client.readContract({
      address: factory,
      abi: CLAIM_FACTORY_KEEPER_ABI,
      functionName: 'modules',
    })
  } catch (err) {
    const msg = err?.shortMessage || err?.message || String(err)
    log(`[claim] factory.modules() error: ${msg}`)
    return { checked: 0, actions: [], errors: [{ kind: 'claim', error: msg }] }
  }

  const normalized = modules.map((raw) => getAddress(raw))
  const actions = []
  const errors = []

  const previews = await mapConcurrent(normalized, READ_CONCURRENCY, async (mod) => {
    try {
      const [due, minOut] = await client.readContract({
        address: mod,
        abi: CLAIM_MODULE_KEEPER_ABI,
        functionName: 'previewWork',
      })
      return { mod, due: Boolean(due), minOut: BigInt(minOut), error: null }
    } catch (err) {
      return { mod, due: false, minOut: 0n, error: err?.shortMessage || err?.message || String(err) }
    }
  })

  for (const item of previews) {
    if (item.error) {
      log(`[claim] error module ${item.mod}: ${item.error}`)
      errors.push({ kind: 'claim', module: item.mod, error: item.error })
      continue
    }
    if (!item.due) continue
    try {
      const res = await execOrDryRun({
        client,
        walletClient,
        account,
        broadcast,
        address: item.mod,
        abi: CLAIM_MODULE_KEEPER_ABI,
        functionName: 'work',
        args: [item.minOut],
        label: `claimModule(${item.mod}).work(${item.minOut})`,
        log,
      })
      actions.push({ kind: 'claim', module: item.mod, minOut: item.minOut.toString(), ...res })
    } catch (err) {
      const msg = err?.shortMessage || err?.message || String(err)
      log(`[claim] error module ${item.mod}: ${msg}`)
      errors.push({ kind: 'claim', module: item.mod, error: msg })
    }
  }

  return { checked: normalized.length, actions, errors }
}

export async function runKeeperPass({ client, walletClient, account, config, tokenCache = new Map(), log = console.log }) {
  const arena = await runArenaTask({
    client,
    walletClient,
    account,
    pad3: config.pad3,
    lookback: config.arenaLookback,
    broadcast: config.broadcast,
    log,
  })
  const pregate = await runPreGateTask({
    client,
    walletClient,
    account,
    pad3: config.pad3,
    preGateVault: config.preGateVault,
    extraTokens: config.preGateTokens,
    lookback: config.preGateLookback,
    slippageBps: config.preGateSlippageBps,
    broadcast: config.broadcast,
    tokenCache,
    log,
  })
  const claim = await runClaimTask({
    client,
    walletClient,
    account,
    claimFactory: config.claimFactory,
    broadcast: config.broadcast,
    log,
  })
  return { arena, pregate, claim }
}
