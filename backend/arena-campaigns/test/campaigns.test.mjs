import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { createCampaignStore } from '../src/store.js'
import { createCampaignServer } from '../src/server.js'

test('campaign store persists atomically, validates fields, and hides DRAFT from public list', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'gang-arena-camp-'))
  const file = path.join(dir, 'campaigns.json')
  try {
    const store = createCampaignStore(file)
    const draft = store.create({
      slug: 'deepseek-vs-claude',
      title: 'DeepSeek vs Claude Gang War',
      subtitle: 'No timer — first to graduate wins 60% of the rival reserve!',
      status: 'DRAFT',
      featured: true,
      sides: [
        { name: 'DeepSeek Red', symbol: 'DSR', color: 'red', tagline: 'Open weights squad' },
        { name: 'Claude Blue', symbol: 'CLB', color: 'blue', tagline: 'Reasoning squad' },
      ],
    })
    assert.equal(draft.status, 'DRAFT')
    assert.equal(store.list({ includeDraft: false }).length, 0)
    assert.equal(store.list({ includeDraft: true }).length, 1)

    const live = store.update('deepseek-vs-claude', { status: 'LIVE', arenaId: 1 })
    assert.equal(live.status, 'LIVE')
    assert.equal(live.arenaId, 1)

    // Reload from disk verifies atomic persistence
    const reloaded = createCampaignStore(file)
    const pub = reloaded.list({ includeDraft: false })
    assert.equal(pub.length, 1)
    assert.equal(pub[0].arenaId, 1)
    assert.equal(pub[0].sides[0].symbol, 'DSR')

    assert.throws(() => reloaded.create({ slug: 'Bad Slug!', title: 'x' }), /slug/)
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})

test('HTTP server protects admin endpoints with Bearer auth and serves public campaign feed', async () => {
  const store = createCampaignStore(null)
  const server = createCampaignServer({ store, adminToken: 'test-ops-secret' })
  await new Promise((r) => server.listen(0, '127.0.0.1', r))
  const base = `http://127.0.0.1:${server.address().port}`

  try {
    // Unauthenticated admin rejected
    const unauth = await fetch(`${base}/api/admin/arena/campaigns`)
    assert.equal(unauth.status, 401)
    const wrong = await fetch(`${base}/api/admin/arena/campaigns`, {
      headers: { authorization: 'Bearer wrong-token' },
    })
    assert.equal(wrong.status, 403)

    // Admin creates UPCOMING + LIVE campaigns
    const created = await fetch(`${base}/api/admin/arena/campaigns`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: 'Bearer test-ops-secret' },
      body: JSON.stringify({
        slug: 'bnb-vs-sol',
        title: 'BNB vs SOL Gang Battle',
        status: 'LIVE',
        featured: true,
        arenaId: 7,
        bonusNote: '1 BNB Official Seed Bonus',
        sides: [
          { name: 'BNB Maxis', symbol: 'BNBM', color: 'gold' },
          { name: 'SOL Defectors', symbol: 'SOLD', color: 'blue' },
        ],
      }),
    })
    assert.equal(created.status, 201)

    // Public feed works on both /api/arena/campaigns and root /arena/campaigns (standalone origin)
    const feed = await fetch(`${base}/api/arena/campaigns`).then((r) => r.json())
    assert.equal(feed.total, 1)
    assert.equal(feed.items[0].slug, 'bnb-vs-sol')
    assert.equal(feed.items[0].arenaId, 7)

    const rootFeed = await fetch(`${base}/arena/campaigns`).then((r) => r.json())
    assert.equal(rootFeed.total, 1)
    assert.equal(rootFeed.items[0].slug, 'bnb-vs-sol')

    // Duplicate slug returns 409; oversized body returns 413; case-insensitive bearer works
    const dup = await fetch(`${base}/admin/arena/campaigns`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: 'bearer test-ops-secret' },
      body: JSON.stringify({ slug: 'bnb-vs-sol', title: 'dup' }),
    })
    assert.equal(dup.status, 409)

    const tooBig = await fetch(`${base}/api/admin/arena/campaigns`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: 'Bearer test-ops-secret' },
      body: JSON.stringify({ slug: 'big-one', title: 'x', rules: 'a'.repeat(40_000) }),
    })
    assert.equal(tooBig.status, 413)

    // Admin updates to ENDED and deletes
    const patched = await fetch(`${base}/api/admin/arena/campaigns/bnb-vs-sol`, {
      method: 'PATCH',
      headers: { 'content-type': 'application/json', authorization: 'Bearer test-ops-secret' },
      body: JSON.stringify({ status: 'ENDED' }),
    }).then((r) => r.json())
    assert.equal(patched.item.status, 'ENDED')

    const del = await fetch(`${base}/api/admin/arena/campaigns/bnb-vs-sol`, {
      method: 'DELETE',
      headers: { authorization: 'Bearer test-ops-secret' },
    })
    assert.equal(del.status, 200)
    const afterDel = await fetch(`${base}/api/arena/campaigns`).then((r) => r.json())
    assert.equal(afterDel.total, 0)
  } finally {
    server.close()
  }
})
