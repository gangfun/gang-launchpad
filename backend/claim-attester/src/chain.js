import { createPublicClient, formatUnits, getAddress, http, isAddress, parseAbi, zeroAddress } from 'viem'
import { bsc, bscTestnet } from 'viem/chains'

export const STATE_NAMES = ['PENDING', 'CLAIM_REQUESTED', 'CLAIMED', 'BURNING']
const DEFAULT_CACHE_TTL_MS = 15_000
const BATCH_SIZE = 10

export const CLAIM_FACTORY_ABI = parseAbi([
  'function modules() view returns (address[])',
  'function count() view returns (uint256)',
  'function registry() view returns (address)',
  'function pad() view returns (address)',
])

export const CLAIM_MODULE_ABI = parseAbi([
  'function moduleType() view returns (bytes32)',
  'function dev() view returns (address)',
  'function payee() view returns (address)',
  'function claimToken() view returns (address)',
  'function claimQuote() view returns (address)',
  'function platform() view returns (uint8)',
  'function targetIdHash() view returns (bytes32)',
  'function claimDuration() view returns (uint64)',
  'function creatorBps() view returns (uint16)',
  'function token() view returns (address)',
  'function quote() view returns (address)',
  'function boundAt() view returns (uint64)',
  'function gradAt() view returns (uint64)',
  'function claimDeadline() view returns (uint64)',
  'function effectiveDeadline() view returns (uint64)',
  'function canExpire() view returns (bool)',
  'function state() view returns (uint8)',
  'function pendingClaimant() view returns (address)',
  'function pendingProofUrlHash() view returns (bytes32)',
  'function claimUnlockAt() view returns (uint64)',
  'function claimNonce() view returns (uint256)',
  'function beneficiary() view returns (address)',
  'function claimedProofUrlHash() view returns (bytes32)',
  'function bountyHeld() view returns (uint256)',
  'function buybackLeft() view returns (uint256)',
  'function unsplit() view returns (uint256)',
])

const ERC20_META_ABI = parseAbi([
  'function name() view returns (string)',
  'function symbol() view returns (string)',
  'function decimals() view returns (uint8)',
])

const factoryListCache = new Map()

export function clearFactoryCache() {
  factoryListCache.clear()
}

export function createChainClient({ rpcUrl, chainId = 56 }) {
  const chain = Number(chainId) === 97 ? bscTestnet : bsc
  return createPublicClient({ chain, transport: http(rpcUrl) })
}

export async function readClaimModule(client, moduleAddress) {
  if (!isAddress(moduleAddress)) throw new Error('invalid module address')
  const addr = getAddress(moduleAddress)
  const fields = [
    'dev', 'claimToken', 'claimQuote', 'platform', 'targetIdHash', 'claimDuration', 'creatorBps',
    'token', 'quote', 'boundAt', 'gradAt', 'claimDeadline', 'effectiveDeadline', 'canExpire',
    'state', 'pendingClaimant', 'pendingProofUrlHash', 'claimUnlockAt', 'claimNonce',
    'beneficiary', 'claimedProofUrlHash', 'bountyHeld', 'buybackLeft', 'unsplit',
  ]
  const res = await client.multicall({
    allowFailure: false,
    contracts: fields.map((functionName) => ({ address: addr, abi: CLAIM_MODULE_ABI, functionName })),
  })
  const obj = Object.fromEntries(fields.map((k, i) => [k, res[i]]))
  const bound = obj.token !== zeroAddress

  let tokenSymbol = ''
  let tokenName = ''
  let quoteSymbol = 'WBNB'
  let quoteDecimals = 18
  try {
    const metaCalls = [
      { address: obj.claimQuote, abi: ERC20_META_ABI, functionName: 'symbol' },
      { address: obj.claimQuote, abi: ERC20_META_ABI, functionName: 'decimals' },
    ]
    if (bound) {
      metaCalls.push({ address: obj.token, abi: ERC20_META_ABI, functionName: 'symbol' })
      metaCalls.push({ address: obj.token, abi: ERC20_META_ABI, functionName: 'name' })
    }
    const meta = await client.multicall({ allowFailure: true, contracts: metaCalls })
    if (meta[0]?.status === 'success') quoteSymbol = meta[0].result
    if (meta[1]?.status === 'success') quoteDecimals = Number(meta[1].result)
    if (meta[2]?.status === 'success') tokenSymbol = meta[2].result
    if (meta[3]?.status === 'success') tokenName = meta[3].result
  } catch {
    // non-fatal metadata lookup
  }

  const incomingTarget = obj.unsplit - (obj.unsplit * BigInt(obj.creatorBps)) / 10_000n
  const stateIdx = Number(obj.state)
  const effectiveBounty = stateIdx <= 1 ? obj.bountyHeld + incomingTarget : obj.bountyHeld

  return {
    module: addr,
    bound,
    dev: obj.dev,
    token: bound ? obj.token : obj.claimToken,
    tokenSymbol,
    tokenName,
    quote: obj.claimQuote,
    quoteSymbol: quoteSymbol === 'WBNB' ? 'BNB' : quoteSymbol,
    quoteDecimals,
    platform: Number(obj.platform),
    targetIdHash: obj.targetIdHash,
    claimDuration: Number(obj.claimDuration),
    creatorBps: Number(obj.creatorBps),
    fullBounty: Number(obj.creatorBps) === 0,
    boundAt: Number(obj.boundAt),
    gradAt: Number(obj.gradAt),
    graduated: Number(obj.gradAt) > 0,
    claimDeadline: Number(obj.claimDeadline),
    effectiveDeadline: Number(obj.effectiveDeadline),
    canExpire: Boolean(obj.canExpire),
    stateIndex: stateIdx,
    state: STATE_NAMES[stateIdx] ?? 'UNKNOWN',
    pendingClaimant: obj.pendingClaimant,
    pendingProofUrlHash: obj.pendingProofUrlHash,
    claimUnlockAt: Number(obj.claimUnlockAt),
    claimNonce: obj.claimNonce.toString(),
    beneficiary: obj.beneficiary,
    claimedProofUrlHash: obj.claimedProofUrlHash,
    bountyWei: effectiveBounty.toString(),
    bountyFormatted: formatUnits(effectiveBounty, quoteDecimals),
    buybackLeftWei: obj.buybackLeft.toString(),
    buybackLeftFormatted: formatUnits(obj.buybackLeft, quoteDecimals),
  }
}

export async function listFactoryModules(client, factoryAddress, { cacheTtlMs = DEFAULT_CACHE_TTL_MS } = {}) {
  if (!factoryAddress || !isAddress(factoryAddress)) return []
  const key = getAddress(factoryAddress)
  const now = Date.now()
  const cached = factoryListCache.get(key)
  if (cached && cacheTtlMs > 0 && now - cached.at < cacheTtlMs) return cached.items

  const list = await client.readContract({
    address: key,
    abi: CLAIM_FACTORY_ABI,
    functionName: 'modules',
  })
  const items = []
  for (let i = 0; i < list.length; i += BATCH_SIZE) {
    const slice = list.slice(i, i + BATCH_SIZE)
    const batch = await Promise.all(slice.map((m) => readClaimModule(client, m)))
    items.push(...batch)
  }
  factoryListCache.set(key, { at: now, items })
  return items
}

export async function isFactoryModule(client, factoryAddress, moduleAddress) {
  if (!factoryAddress || !isAddress(factoryAddress) || !isAddress(moduleAddress)) return false
  const target = getAddress(moduleAddress).toLowerCase()
  const list = await client.readContract({
    address: getAddress(factoryAddress),
    abi: CLAIM_FACTORY_ABI,
    functionName: 'modules',
  })
  return list.some((a) => a.toLowerCase() === target)
}
