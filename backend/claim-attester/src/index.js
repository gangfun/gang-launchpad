import { createChainClient } from './chain.js'
import { createAttesterServer } from './server.js'

const PORT = Number(process.env.PORT ?? 8790)
const CHAIN_ID = Number(process.env.CHAIN_ID ?? 56)
const RPC_URL = process.env.BSC_RPC_URL ?? process.env.GANG_RPC_URL ?? 'https://bsc-dataseed.binance.org'
const FACTORY = process.env.GANG_CLAIM_FACTORY ?? null
const ATTESTER_PK = process.env.CLAIM_ATTESTER_PRIVATE_KEY ?? null

const chainClient = createChainClient({ rpcUrl: RPC_URL, chainId: CHAIN_ID })
const server = createAttesterServer({
  attesterPrivateKey: ATTESTER_PK,
  chainId: CHAIN_ID,
  factoryAddress: FACTORY,
  chainClient,
})

server.listen(PORT, () => {
  console.log(`[claim-attester] listening on :${PORT} (chainId=${CHAIN_ID}, factory=${FACTORY ?? 'unset'})`)
})
