import { createCampaignStore } from './store.js'
import { createCampaignServer } from './server.js'

const port = Number(process.env.PORT || 8788)
const host = process.env.HOST || '0.0.0.0'
const dataFile = process.env.ARENA_CAMPAIGNS_DATA || './data/campaigns.json'
const adminToken = process.env.ARENA_ADMIN_TOKEN || ''

const store = createCampaignStore(dataFile)
const server = createCampaignServer({ store, adminToken })

server.listen(port, host, () => {
  console.log(`gang arena-campaigns listening on http://${host}:${port} (data=${dataFile})`)
})
