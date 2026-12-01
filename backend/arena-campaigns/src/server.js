import crypto from 'node:crypto'
import http from 'node:http'
import { createCampaignStore } from './store.js'

const CORS_HEADERS = {
  'access-control-allow-origin': '*',
  'access-control-allow-headers': 'content-type, authorization',
  'access-control-allow-methods': 'GET,POST,PATCH,DELETE,OPTIONS',
}

function sendJson(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', ...CORS_HEADERS })
  res.end(JSON.stringify(body))
}

async function readJsonBody(req, maxBytes = 32_768) {
  const chunks = []
  let size = 0
  for await (const c of req) {
    size += c.length
    if (size > maxBytes) {
      const err = new Error('request body too large')
      err.status = 413
      throw err
    }
    chunks.push(c)
  }
  const text = Buffer.concat(chunks).toString('utf8').trim()
  return text ? JSON.parse(text) : {}
}

function checkBearer(req, expectedToken) {
  if (!expectedToken) return { ok: false, status: 503, error: 'ARENA_ADMIN_TOKEN is not configured' }
  const auth = String(req.headers.authorization ?? '')
  const m = auth.match(/^Bearer\s+(.+)$/i)
  if (!m) return { ok: false, status: 401, error: 'missing Bearer token' }
  const provided = m[1].trim()
  const a = Buffer.from(provided, 'utf8')
  const b = Buffer.from(expectedToken, 'utf8')
  if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) {
    return { ok: false, status: 403, error: 'invalid admin token' }
  }
  return { ok: true }
}

/**
 * Ops-configurable Arena Campaign HTTP API (Gang War style):
 *  - Public (accepts both `/api/...` and root `/...` so reverse proxies and standalone origins both work):
 *    - GET  /health
 *    - GET  [/api]/arena/campaigns[?status=LIVE|UPCOMING|ENDED]
 *    - GET  [/api]/arena/campaigns/:slug
 *  - Admin (Bearer ARENA_ADMIN_TOKEN):
 *    - GET    [/api]/admin/arena/campaigns
 *    - POST   [/api]/admin/arena/campaigns
 *    - PATCH  [/api]/admin/arena/campaigns/:slug
 *    - DELETE [/api]/admin/arena/campaigns/:slug
 */
export function createCampaignServer({ store = createCampaignStore(), adminToken = '' } = {}) {
  return http.createServer(async (req, res) => {
    try {
      if (req.method === 'OPTIONS') {
        res.writeHead(204, CORS_HEADERS)
        res.end()
        return
      }

      const url = new URL(req.url ?? '/', 'http://localhost')
      const rawPath = url.pathname
      const pathname = rawPath.startsWith('/api/') ? rawPath.slice(4) : rawPath

      if (req.method === 'GET' && pathname === '/health') {
        return sendJson(res, 200, { ok: true, campaigns: store.count() })
      }

      // Public routes
      if (req.method === 'GET' && pathname === '/arena/campaigns') {
        const status = url.searchParams.get('status') || null
        const items = store.list({ includeDraft: false, status })
        return sendJson(res, 200, { items, total: items.length })
      }
      if (req.method === 'GET' && pathname.startsWith('/arena/campaigns/')) {
        const slug = decodeURIComponent(pathname.slice('/arena/campaigns/'.length)).trim()
        const item = store.get(slug, { includeDraft: false })
        if (!item) return sendJson(res, 404, { error: 'campaign not found' })
        return sendJson(res, 200, { item })
      }

      // Admin routes
      if (pathname === '/admin/arena/campaigns' || pathname.startsWith('/admin/arena/campaigns/')) {
        const auth = checkBearer(req, adminToken)
        if (!auth.ok) return sendJson(res, auth.status, { error: auth.error })

        if (req.method === 'GET' && pathname === '/admin/arena/campaigns') {
          const items = store.list({ includeDraft: true })
          return sendJson(res, 200, { items, total: items.length })
        }
        if (req.method === 'POST' && pathname === '/admin/arena/campaigns') {
          const body = await readJsonBody(req)
          const item = store.create(body)
          return sendJson(res, 201, { item })
        }
        if (pathname.startsWith('/admin/arena/campaigns/')) {
          const slug = decodeURIComponent(pathname.slice('/admin/arena/campaigns/'.length)).trim()
          if (req.method === 'PATCH') {
            const body = await readJsonBody(req)
            const item = store.update(slug, body)
            if (!item) return sendJson(res, 404, { error: 'campaign not found' })
            return sendJson(res, 200, { item })
          }
          if (req.method === 'DELETE') {
            const removed = store.remove(slug)
            if (!removed) return sendJson(res, 404, { error: 'campaign not found' })
            return sendJson(res, 200, { deleted: true, slug })
          }
        }
      }

      sendJson(res, 404, { error: 'not found' })
    } catch (err) {
      if (err?.status && err.status >= 400 && err.status < 500) {
        return sendJson(res, err.status, { error: err.message })
      }
      if (err instanceof SyntaxError || err instanceof URIError) {
        return sendJson(res, 400, { error: 'invalid request payload or URI' })
      }
      sendJson(res, 500, { error: 'internal server error' })
    }
  })
}
