import {
  createPublicClient, encodeFunctionData, formatUnits, getAddress, isAddress, parseAbi,
} from 'viem'
import { NOT_ON_MAINNET, padNets, rpcTransport } from './gangpad.js'
import { walletFor } from './fair.js'
import { revertOf as revertIn, step } from './steps.js'

/**
 * `gang arena <list|status|settle|refund> [--id <n>] [--token <0x…>] [--who <0x…>] [--testnet]`
 * — Pad3ArenaModule (AI 斗兽场 / 代币大逃杀) on GangLaunchpad 3.0.
 */

export const ARENA_STATES = ['NONE', 'ACTIVE', 'SETTLED']

export const ARENA_ERRORS = [
  'error ArenaClosed()', 'error NotArenaCurator()', 'error BadArenaParams()',
  'error BadOverflowModule()', 'error ArenaNotFound()', 'error ArenaNotSettleable()',
  'error ArenaEnded()', 'error NotSettledLoser()', 'error NothingToClaim()',
]

const ERC20_META_ABI = parseAbi([
  'function decimals() view returns (uint8)',
  'function symbol() view returns (string)',
  'function allowance(address owner, address spender) view returns (uint256)',
  'function approve(address spender, uint256 amount) returns (bool)',
])

export const ARENA_ABI = parseAbi([
  'function setArenaOpen(bool open, bool permissionless)',
  'function setArenaCurator(address curator, bool allowed)',
  'function setArenaDeps(address seedVault, address handlerAdmin, address buybackFactory)',
  'function createArena((string name, string symbol, string logoURI, string metaURI, address captain, address overflowModule)[] sides, (address quote, address refPool, uint256 gradBnb, uint32 duration, uint32 overtimeWindow, uint32 overtimeStep, uint8 maxOvertimes, uint16 deserterFeeBps, uint16 agentWindowMinutes, uint16 buyTaxBps, uint16 sellTaxBps, uint256 seedAmount) params) payable returns (uint64 arenaId, address[] tokens)',
  'function settleArena(uint64 arenaId)',
  'function claimLoserRefund(address loserToken) returns (uint256 payout)',
  'function getArena(uint64 arenaId) view returns ((uint64 id, uint8 state, uint8 sideCount, uint8 overtimeUsed, uint8 maxOvertimes, bool koTriggered, uint16 deserterFeeBps, uint16 lootBps, uint16 refundBps, uint40 startAt, uint40 endAt, uint32 overtimeWindow, uint32 overtimeStep, address creator, address quote, address winner, address leader, uint40 leaderReachedAt))',
  'function getArenaSides(uint64 arenaId) view returns ((address token, address captain, address overflowModule, uint256 realQuote, uint256 bonusPool, uint256 score, uint256 gradAmt, bool graduated, uint256 loserRefundPool, uint256 loserRefundRemaining, uint256 loserSupplySnapshot)[])',
  'function arenaOfToken(address token) view returns (uint64)',
  'function arenaCount() view returns (uint64)',
  'function arenaConfig() view returns (bool open, bool permissionless, address seedVault, address handlerAdmin, address buybackFactory)',
  'function isArenaCurator(address who) view returns (bool)',
  'function previewLoserRefund(address loserToken, address user) view returns (uint256 tokenBalance, uint256 refundAmount)',
  'function canSettleArena(uint64 arenaId) view returns (bool)',
  'event ArenaOpenSet(bool open, bool permissionless)',
  'event ArenaCuratorSet(address indexed curator, bool allowed)',
  'event ArenaDepsSet(address indexed seedVault, address indexed handlerAdmin, address indexed buybackFactory)',
  'event ArenaCreated(uint64 indexed arenaId, address indexed creator, address indexed quote, uint40 startAt, uint40 endAt, uint16 deserterFeeBps, uint256 seedAmount, address[] tokens)',
  'event ArenaLeaderChanged(uint64 indexed arenaId, address indexed leader, uint256 score)',
  'event ArenaOvertime(uint64 indexed arenaId, address indexed challenger, uint8 overtimeUsed, uint40 newEndAt)',
  'event ArenaKO(uint64 indexed arenaId, address indexed winner, uint256 score)',
  'event DeserterFeeAccrued(uint64 indexed arenaId, address indexed token, uint256 fee, uint256 bonusPool)',
  'event ArenaSettled(uint64 indexed arenaId, address indexed winner, uint256 totalLoot, uint256 curveSpent, uint256 overflowToBuyback, uint256 totalRefund, uint256 totalEco)',
  'event LoserRefundClaimed(uint64 indexed arenaId, address indexed loserToken, address indexed user, uint256 tokensBurned, uint256 quoteOut)',
  ...ARENA_ERRORS,
])

export const ARENA_EVENT_ABIS = [ARENA_ABI]

export async function simulateArena(client, from, to, functionName, args, value = 0n) {
  try {
    const res = await client.simulateContract({ account: from, address: to, abi: ARENA_ABI, functionName, args, value })
    return { ok: true, result: res.result }
  } catch (e) {
    const rev = revertIn(e, ARENA_ABI)
    return { failed: { error: rev?.errorName || e.shortMessage || e.message.split('\n')[0] } }
  }
}

export async function runArena(sub, { opt, flag, out, fail, summarize }) {
  const testnet = flag('testnet')
  if (!sub || !['list', 'status', 'settle', 'refund'].includes(sub)) {
    return fail('usage: gang arena <list|status|settle|refund> [--id <arenaId>] [--token <loserToken>] [--who <0x…>] [--testnet]')
  }

  const net = padNets('v3')[testnet ? 'testnet' : 'mainnet']
  if (!net.pad) return fail(NOT_ON_MAINNET)
  const pad = getAddress(net.pad)
  const client = createPublicClient({ chain: net.chain, transport: rpcTransport(net.rpcs) })
  const read = (address, abi, functionName, args = []) => client.readContract({ address, abi, functionName, args })

  if (sub === 'list') {
    const [count, cfg] = await Promise.all([
      read(pad, ARENA_ABI, 'arenaCount'),
      read(pad, ARENA_ABI, 'arenaConfig'),
    ])
    const total = Number(count)
    const rawLimit = Number(opt('limit'))
    const maxItems = Number.isInteger(rawLimit) && rawLimit > 0 ? Math.min(rawLimit, 50) : 10
    const limit = Math.min(total, maxItems)
    const ids = Array.from({ length: limit }, (_, i) => BigInt(total - i))
    const arenas = await Promise.all(ids.map(async (id) => {
      const [a, canSettle] = await Promise.all([
        read(pad, ARENA_ABI, 'getArena', [id]),
        read(pad, ARENA_ABI, 'canSettleArena', [id]),
      ])
      return {
        id: Number(a.id),
        state: ARENA_STATES[Number(a.state)] ?? 'UNKNOWN',
        sideCount: Number(a.sideCount),
        overtimeUsed: Number(a.overtimeUsed),
        koTriggered: Boolean(a.koTriggered),
        startAt: Number(a.startAt),
        endAt: Number(a.endAt),
        winner: a.winner,
        leader: a.leader,
        canSettle: Boolean(canSettle),
      }
    }))
    return out({
      success: true,
      chainId: Number(net.chainId),
      pad,
      config: { open: Boolean(cfg[0]), permissionless: Boolean(cfg[1]), seedVault: cfg[2], handlerAdmin: cfg[3], buybackFactory: cfg[4] },
      total,
      arenas,
    })
  }

  if (sub === 'status') {
    let idStr = opt('id')
    const tokOpt = opt('token')
    if (!idStr && tokOpt && isAddress(tokOpt)) {
      const found = await read(pad, ARENA_ABI, 'arenaOfToken', [getAddress(tokOpt)])
      idStr = String(found)
    }
    if (!idStr || !/^\d+$/.test(idStr) || Number(idStr) <= 0) {
      return fail('--id <arenaId> (or --token <0x…>) is required', { got: idStr ?? null })
    }
    const aid = BigInt(idStr)
    const [a, sides, canSettle] = await Promise.all([
      read(pad, ARENA_ABI, 'getArena', [aid]),
      read(pad, ARENA_ABI, 'getArenaSides', [aid]),
      read(pad, ARENA_ABI, 'canSettleArena', [aid]),
    ])
    if (Number(a.id) === 0) return fail('ArenaNotFound', { id: Number(aid) })
    const quoteAddr = a.quote
    const isWbnb = quoteAddr.toLowerCase() === String(net.wbnb || '').toLowerCase()
    let quoteDecimals = 18
    let quoteSymbol = 'BNB'
    if (!isWbnb) {
      const [dec, sym] = await Promise.all([
        read(quoteAddr, ERC20_META_ABI, 'decimals').catch(() => 18),
        read(quoteAddr, ERC20_META_ABI, 'symbol').catch(() => 'QUOTE'),
      ])
      quoteDecimals = Number(dec)
      quoteSymbol = String(sym)
    }
    const who = opt('who') || opt('from')
    const sideRows = await Promise.all(sides.map(async (s) => {
      const sym = await read(s.token, ERC20_META_ABI, 'symbol').catch(() => 'SIDE')
      const row = {
        token: s.token,
        symbol: String(sym),
        captain: s.captain,
        overflowModule: s.overflowModule,
        realQuote: formatUnits(s.realQuote, quoteDecimals),
        bonusPool: formatUnits(s.bonusPool, quoteDecimals),
        score: formatUnits(s.score, quoteDecimals),
        gradAmt: formatUnits(s.gradAmt, quoteDecimals),
        graduated: Boolean(s.graduated),
        loserRefundPool: formatUnits(s.loserRefundPool, quoteDecimals),
        loserRefundRemaining: formatUnits(s.loserRefundRemaining, quoteDecimals),
      }
      if (who && isAddress(who)) {
        const [bal, ref] = await read(pad, ARENA_ABI, 'previewLoserRefund', [s.token, getAddress(who)])
        row.userRefund = { tokenBalance: formatUnits(bal, 18), refundAmount: formatUnits(ref, quoteDecimals) }
      }
      return row
    }))
    return out({
      success: true,
      chainId: Number(net.chainId),
      pad,
      arena: {
        id: Number(a.id),
        state: ARENA_STATES[Number(a.state)] ?? 'UNKNOWN',
        sideCount: Number(a.sideCount),
        overtimeUsed: Number(a.overtimeUsed),
        maxOvertimes: Number(a.maxOvertimes),
        koTriggered: Boolean(a.koTriggered),
        deserterFeeBps: Number(a.deserterFeeBps),
        lootBps: Number(a.lootBps),
        refundBps: Number(a.refundBps),
        startAt: Number(a.startAt),
        endAt: Number(a.endAt),
        quote: quoteAddr,
        quoteSymbol,
        quoteDecimals,
        winner: a.winner,
        leader: a.leader,
        canSettle: Boolean(canSettle),
      },
      sides: sideRows,
    })
  }

  const me = walletFor({ chainId: net.chainId }, opt('from'))
  if (sub === 'settle') {
    const idStr = opt('id')
    if (!idStr || !/^\d+$/.test(idStr) || Number(idStr) <= 0) return fail('--id <arenaId> is required')
    const aid = BigInt(idStr)
    const sim = await simulateArena(client, me, pad, 'settleArena', [aid])
    if (sim.failed) return out({ success: false, ...sim.failed, pad, arenaId: Number(aid) })
    const data = encodeFunctionData({ abi: ARENA_ABI, functionName: 'settleArena', args: [aid] })
    return out(step({ chainId: net.chainId }, { from: me, to: pad, data }, {
      action: 'arena-settle', pad, arenaId: Number(aid),
      note: 'Permissionless settlement: injects 60% loser loot + winner bonus into winner burn (overflow -> TWAP buyback), unlocks 30% loser refunds.',
    }, flag('calldata'), summarize))
  }

  // refund
  const tokOpt = opt('token')
  if (!tokOpt || !isAddress(tokOpt)) return fail('--token <loserToken> is required')
  const loserToken = getAddress(tokOpt)
  const [[bal, refundAmt], aid] = await Promise.all([
    read(pad, ARENA_ABI, 'previewLoserRefund', [loserToken, me]),
    read(pad, ARENA_ABI, 'arenaOfToken', [loserToken]),
  ])
  if (bal === 0n || refundAmt === 0n) {
    return out({ success: false, error: 'NothingToClaim', pad, token: loserToken })
  }
  let quoteDecimals = 18
  let quoteSymbol = 'BNB'
  if (aid > 0n) {
    const a = await read(pad, ARENA_ABI, 'getArena', [aid])
    const quoteAddr = a.quote
    const isWbnb = quoteAddr.toLowerCase() === String(net.wbnb || '').toLowerCase()
    if (!isWbnb) {
      const [dec, sym] = await Promise.all([
        read(quoteAddr, ERC20_META_ABI, 'decimals').catch(() => 18),
        read(quoteAddr, ERC20_META_ABI, 'symbol').catch(() => 'QUOTE'),
      ])
      quoteDecimals = Number(dec)
      quoteSymbol = String(sym)
    }
  }
  const allowance = await read(loserToken, ERC20_META_ABI, 'allowance', [me, pad])
  const steps = []
  if (allowance < bal) {
    const approveData = encodeFunctionData({ abi: ERC20_META_ABI, functionName: 'approve', args: [pad, bal] })
    steps.push(step({ chainId: net.chainId }, { from: me, to: loserToken, data: approveData }, {
      action: 'arena-refund-approve', token: loserToken, spender: pad, amount: formatUnits(bal, 18),
    }, flag('calldata'), summarize))
  } else {
    const sim = await simulateArena(client, me, pad, 'claimLoserRefund', [loserToken])
    if (sim.failed) return out({ success: false, ...sim.failed, pad, token: loserToken })
  }
  const claimData = encodeFunctionData({ abi: ARENA_ABI, functionName: 'claimLoserRefund', args: [loserToken] })
  steps.push(step({ chainId: net.chainId }, { from: me, to: pad, data: claimData }, {
    action: 'arena-refund-claim', pad, token: loserToken, tokensBurned: formatUnits(bal, 18),
    estRefund: formatUnits(refundAmt, quoteDecimals), quoteSymbol,
  }, flag('calldata'), summarize))

  return out(steps.length === 1 ? steps[0] : { success: true, action: 'arena-refund', steps })
}
