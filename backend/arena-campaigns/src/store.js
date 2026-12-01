import fs from 'node:fs'
import path from 'node:path'

export const CAMPAIGN_STATUSES = ['DRAFT', 'UPCOMING', 'LIVE', 'ENDED']
const ALLOWED_COLORS = new Set(['red', 'blue', 'gold', 'green'])
const SLUG_RE = /^[a-z0-9][a-z0-9-]{1,62}[a-z0-9]$/

export class StoreError extends Error {
  constructor(message, status = 400) {
    super(message)
    this.status = status
  }
}

function cleanStr(v, maxLen = 200) {
  return String(v ?? '').trim().slice(0, maxLen)
}

function cleanUrl(v) {
  const s = cleanStr(v, 500)
  if (!s) return ''
  try {
    const u = new URL(s)
    if (u.protocol !== 'https:' && u.protocol !== 'http:') throw new StoreError('invalid url', 400)
    return u.toString()
  } catch {
    throw new StoreError('bannerUrl must be a valid http(s) URL', 400)
  }
}

function normalizeSides(sides) {
  if (sides == null) return []
  if (!Array.isArray(sides) || sides.length > 4) {
    throw new StoreError('sides must be an array of at most 4 items', 400)
  }
  return sides.map((s, idx) => {
    const name = cleanStr(s?.name, 60)
    const symbol = cleanStr(s?.symbol, 16)
    if (!name || !symbol) throw new StoreError(`side #${idx + 1} requires name and symbol`, 400)
    const colorRaw = cleanStr(s?.color, 16).toLowerCase()
    const color = ALLOWED_COLORS.has(colorRaw) ? colorRaw : (['red', 'blue', 'gold', 'green'][idx % 4])
    return {
      name,
      symbol,
      color,
      tagline: cleanStr(s?.tagline, 160),
      captain: cleanStr(s?.captain, 64),
    }
  })
}

export function normalizeCampaignInput(input, existing = null) {
  const rawSlug = existing ? existing.slug : cleanStr(input?.slug, 64).toLowerCase()
  if (!SLUG_RE.test(rawSlug)) {
    throw new StoreError('slug must be 3-64 lowercase alphanumeric characters or hyphens', 400)
  }
  const title = cleanStr(input?.title ?? existing?.title, 120)
  if (!title) throw new StoreError('title is required', 400)

  const status = cleanStr(input?.status ?? existing?.status ?? 'DRAFT', 16).toUpperCase()
  if (!CAMPAIGN_STATUSES.includes(status)) {
    throw new StoreError(`status must be one of ${CAMPAIGN_STATUSES.join(', ')}`, 400)
  }

  let arenaId = existing ? existing.arenaId : null
  if (input?.arenaId !== undefined) {
    if (input.arenaId === null || input.arenaId === '' || input.arenaId === 0) {
      arenaId = null
    } else {
      const n = Number(input.arenaId)
      if (!Number.isInteger(n) || n < 1) throw new StoreError('arenaId must be null or a positive integer', 400)
      arenaId = n
    }
  }

  const sortOrder = input?.sortOrder !== undefined ? Number(input.sortOrder) : (existing?.sortOrder ?? 100)
  if (!Number.isFinite(sortOrder)) throw new StoreError('sortOrder must be a number', 400)

  const now = new Date().toISOString()
  return {
    slug: rawSlug,
    title,
    subtitle: cleanStr(input?.subtitle ?? existing?.subtitle ?? '', 280),
    badge: cleanStr(input?.badge ?? existing?.badge ?? '', 40),
    rules: cleanStr(input?.rules ?? existing?.rules ?? '', 1200),
    bonusNote: cleanStr(input?.bonusNote ?? existing?.bonusNote ?? '', 160),
    bannerUrl: input?.bannerUrl !== undefined ? cleanUrl(input.bannerUrl) : (existing?.bannerUrl ?? ''),
    status,
    featured: input?.featured !== undefined ? Boolean(input.featured) : Boolean(existing?.featured),
    sortOrder: Math.trunc(sortOrder),
    arenaId,
    sides: input?.sides !== undefined ? normalizeSides(input.sides) : (existing?.sides ?? []),
    createdAt: existing?.createdAt ?? now,
    updatedAt: now,
  }
}

export function sortCampaigns(list) {
  const rank = { LIVE: 0, UPCOMING: 1, ENDED: 2, DRAFT: 3 }
  return [...list].sort((a, b) => {
    if (a.featured !== b.featured) return a.featured ? -1 : 1
    const ra = rank[a.status] ?? 9
    const rb = rank[b.status] ?? 9
    if (ra !== rb) return ra - rb
    if (a.sortOrder !== b.sortOrder) return a.sortOrder - b.sortOrder
    return String(b.updatedAt).localeCompare(String(a.updatedAt))
  })
}

export function createCampaignStore(filePath = null) {
  const map = new Map()

  if (filePath && fs.existsSync(filePath)) {
    const raw = JSON.parse(fs.readFileSync(filePath, 'utf8'))
    if (Array.isArray(raw)) {
      for (const item of raw) {
        if (item?.slug) map.set(item.slug, item)
      }
    }
  }

  function persist(values) {
    if (!filePath) return
    const dir = path.dirname(filePath)
    fs.mkdirSync(dir, { recursive: true })
    const tmp = `${filePath}.${process.pid}.${Date.now()}.tmp`
    fs.writeFileSync(tmp, JSON.stringify(sortCampaigns(values), null, 2) + '\n', 'utf8')
    fs.renameSync(tmp, filePath)
  }

  return {
    count() {
      return map.size
    },
    list({ includeDraft = false, status = null } = {}) {
      let rows = [...map.values()]
      if (!includeDraft) rows = rows.filter((c) => c.status !== 'DRAFT')
      if (status) rows = rows.filter((c) => c.status === String(status).toUpperCase())
      return sortCampaigns(rows)
    },
    get(slug, { includeDraft = false } = {}) {
      const c = map.get(String(slug ?? '').toLowerCase()) || null
      if (!c) return null
      if (!includeDraft && c.status === 'DRAFT') return null
      return c
    },
    create(input) {
      const c = normalizeCampaignInput(input, null)
      if (map.has(c.slug)) throw new StoreError(`campaign "${c.slug}" already exists`, 409)
      persist([...map.values(), c])
      map.set(c.slug, c)
      return c
    },
    update(slug, patch) {
      const key = String(slug ?? '').toLowerCase()
      const existing = map.get(key)
      if (!existing) return null
      const updated = normalizeCampaignInput(patch, existing)
      const next = [...map.values()].map((item) => (item.slug === key ? updated : item))
      persist(next)
      map.set(key, updated)
      return updated
    },
    remove(slug) {
      const key = String(slug ?? '').toLowerCase()
      if (!map.has(key)) return false
      const next = [...map.values()].filter((item) => item.slug !== key)
      persist(next)
      map.delete(key)
      return true
    },
  }
}
