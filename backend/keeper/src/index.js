import { createPublicClient, createWalletClient, http } from 'viem'
import { privateKeyToAccount } from 'viem/accounts'
import { bsc, bscTestnet } from 'viem/chains'
import { runKeeperPass } from './tasks.js'

function parseArgs(argv) {
  const flags = new Set()
  let intervalSec = null
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--once' || a === '--broadcast') flags.add(a)
    if (a === '--interval' && argv[i + 1]) intervalSec = Number(argv[++i])
  }
  return { once: flags.has('--once'), broadcastFlag: flags.has('--broadcast'), intervalSec }
}

function loadConfig(argv) {
  const { once, broadcastFlag, intervalSec } = parseArgs(argv)
  const chainId = Number(process.env.CHAIN_ID || 56)
  const chain = chainId === 97 ? bscTestnet : bsc
  const rpcUrl = process.env.RPC_URL || (chainId === 97 ? 'https://bsc-testnet-rpc.publicnode.com' : 'https://bsc-dataseed.binance.org')
  const broadcast = broadcastFlag || String(process.env.KEEPER_BROADCAST || '').toLowerCase() === 'true'
  const privateKey = process.env.KEEPER_PRIVATE_KEY || ''
  if (broadcast && !/^0x[0-9a-fA-F]{64}$/.test(privateKey)) {
    throw new Error('KEEPER_PRIVATE_KEY (0x + 64 hex chars) is required when broadcast is enabled')
  }
  const interval = intervalSec ?? Number(process.env.INTERVAL_SECONDS || 15)
  const preGateTokens = String(process.env.PREGATE_TOKENS || '')
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean)

  return {
    once,
    chainId,
    chain,
    rpcUrl,
    intervalSeconds: Number.isFinite(interval) && interval >= 3 ? interval : 15,
    pad3: process.env.PAD3 || '',
    preGateVault: process.env.PREGATE_VAULT || '',
    claimFactory: process.env.CLAIM_FACTORY || '',
    preGateTokens,
    arenaLookback: Number(process.env.ARENA_LOOKBACK || 50),
    preGateLookback: Number(process.env.PREGATE_LOOKBACK || 100),
    preGateSlippageBps: Number(process.env.PREGATE_SLIPPAGE_BPS || 100),
    broadcast,
    privateKey,
  }
}

async function main() {
  const config = loadConfig(process.argv.slice(2))
  const transport = http(config.rpcUrl)
  const client = createPublicClient({ chain: config.chain, transport })
  const account = config.broadcast ? privateKeyToAccount(config.privateKey) : null
  const walletClient = config.broadcast ? createWalletClient({ account, chain: config.chain, transport }) : null

  const log = (msg) => console.log(`${new Date().toISOString()} ${msg}`)
  log(
    `[boot] chain=${config.chainId} mode=${config.broadcast ? `BROADCAST (${account.address})` : 'DRY-RUN'} `
      + `pad3=${config.pad3 || 'off'} pregate=${config.preGateVault || 'off'} claimFactory=${config.claimFactory || 'off'}`,
  )

  let stopped = false
  let timer = null
  const tokenCache = new Map()
  const stop = () => {
    stopped = true
    if (timer) {
      clearInterval(timer)
      timer = null
    }
  }
  process.on('SIGINT', stop)
  process.on('SIGTERM', stop)

  let running = false
  const tick = async () => {
    if (running || stopped) return
    running = true
    try {
      const res = await runKeeperPass({ client, walletClient, account, config, tokenCache, log })
      const totalActions = res.arena.actions.length + res.pregate.actions.length + res.claim.actions.length
      const totalErrors = res.arena.errors.length + res.pregate.errors.length + res.claim.errors.length
      log(
        `[tick] checked arena=${res.arena.checked} pregate=${res.pregate.checked} claim=${res.claim.checked} `
          + `actions=${totalActions} errors=${totalErrors}`,
      )
    } catch (err) {
      log(`[tick] fatal pass error: ${err?.message || String(err)}`)
    } finally {
      running = false
    }
  }

  await tick()
  if (config.once || stopped) return

  timer = setInterval(() => {
    if (stopped) {
      stop()
      return
    }
    tick()
  }, config.intervalSeconds * 1000)
}

main().catch((err) => {
  console.error(err?.message || err)
  process.exit(1)
})
