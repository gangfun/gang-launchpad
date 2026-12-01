#!/usr/bin/env node
import fs from 'node:fs'

const MAINNET_SAFE = '0x2866369F7acEFC9760bdE7779362fae5cD68B41E'
const MAINNET_HANDLER_ADMIN = '0xC833CEC2B283759003945C0Bf8C048aB1949Af76'
// GangHandlerAdmin.setFactory(address,bool) selector
const SEL_SET_FACTORY = '0x71013c10'

function usage() {
  console.error(
    'Usage: node scripts/gen-wave1-safe-batch.mjs --factory <0xClaimFactory> [--admin <0xHandlerAdmin>] [--safe <0xSafe>] [--chain-id 56] [--out <path>]',
  )
  process.exit(1)
}

function padAddr(a) {
  return a.replace(/^0x/i, '').toLowerCase().padStart(64, '0')
}

function isAddr(a) {
  return typeof a === 'string' && /^0x[0-9a-fA-F]{40}$/.test(a) && !/^0x0{40}$/i.test(a)
}

const args = process.argv.slice(2)
let factory = ''
let admin = MAINNET_HANDLER_ADMIN
let safe = MAINNET_SAFE
let chainId = '56'
let outPath = ''

for (let i = 0; i < args.length; i++) {
  const k = args[i]
  if (k === '--factory') factory = args[++i] || ''
  else if (k === '--admin') admin = args[++i] || ''
  else if (k === '--safe') safe = args[++i] || ''
  else if (k === '--chain-id') chainId = String(args[++i] || '56')
  else if (k === '--out') outPath = args[++i] || ''
  else usage()
}

if (!isAddr(factory) || !isAddr(admin) || !isAddr(safe)) usage()

const calldata = `${SEL_SET_FACTORY}${padAddr(factory)}${'1'.padStart(64, '0')}`
const batch = {
  version: '1.0',
  chainId,
  createdAt: 0,
  meta: {
    name: 'gang: Wave 1 — authorize GangClaimModuleFactory on GangHandlerAdmin',
    txBuilderVersion: '1.16.5',
    createdFromSafeAddress: safe,
  },
  transactions: [
    {
      to: admin,
      value: '0',
      data: calldata,
      contractMethod: null,
      contractInputsValues: null,
    },
  ],
}

const json = `${JSON.stringify(batch, null, 2)}\n`
if (outPath) {
  fs.writeFileSync(outPath, json, 'utf8')
  console.error(`Wrote Safe Transaction Builder batch to ${outPath}`)
} else {
  process.stdout.write(json)
}
