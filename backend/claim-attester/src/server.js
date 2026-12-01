import http from 'node:http'
import { formatUnits, getAddress, isAddress } from 'viem'
import { buildProofText, hashProofUrl, normalizeTarget } from './target.js'
import { verifyPublicProof } from './verify.js'
import { signClaimAttestation } from './signer.js'
import { renderCheckCardSvg } from './card.js'
import { isFactoryModule, listFactoryModules, readClaimModule } from './chain.js'

function sendJson(res, status, body) {
  const raw = JSON.stringify(body)
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'access-control-allow-origin': '*',
    'access-control-allow-headers': 'content-type',
    'access-control-allow-methods': 'GET,POST,OPTIONS',
  })
  res.end(raw)
}

async function readJsonBody(req, maxBytes = 16_384) {
  const chunks = []
  let size = 0
  for await (const c of req) {
    size += c.length
    if (size > maxBytes) throw new Error('request body too large')
    chunks.push(c)
  }
  const text = Buffer.concat(chunks).toString('utf8').trim()
  return text ? JSON.parse(text) : {}
}

/**
 * Creates the HTTP server handling:
 *  - GET  /health
 *  - GET  /api/claim/challenge?module=0x...&claimant=0x...&nonce=0
 *  - POST /api/claim/attest
 *  - GET  /api/claim/module/:address
 *  - GET  /api/claim/targets/:platform/:target...
 *  - GET  /api/claim/card.svg?...
 */
export function createAttesterServer({
  attesterPrivateKey,
  chainId = 56,
  factoryAddress = null,
  chainClient = null,
  readModuleImpl = readClaimModule,
  listModulesImpl = listFactoryModules,
  isFactoryModuleImpl = isFactoryModule,
  verifyProofImpl = verifyPublicProof,
  fetchImpl = globalThis.fetch,
  attestTtlSeconds = 1800,
  nowSecImpl = () => Math.floor(Date.now() / 1000),
} = {}) {
  return http.createServer(async (req, res) => {
    try {
      if (req.method === 'OPTIONS') {
        res.writeHead(204, {
          'access-control-allow-origin': '*',
          'access-control-allow-headers': 'content-type',
          'access-control-allow-methods': 'GET,POST,OPTIONS',
        })
        res.end()
        return
      }

      const url = new URL(req.url ?? '/', 'http://localhost')
      const path = url.pathname

      if (req.method === 'GET' && path === '/health') {
        sendJson(res, 200, { ok: true, chainId: Number(chainId), factory: factoryAddress })
        return
      }

      if (req.method === 'GET' && path === '/api/claim/challenge') {
        const moduleAddress = url.searchParams.get('module')
        const claimant = url.searchParams.get('claimant')
        let nonce = url.searchParams.get('nonce')
        if (nonce == null && chainClient && isAddress(moduleAddress)) {
          const mod = await readModuleImpl(chainClient, moduleAddress)
          nonce = mod.claimNonce
        }
        const proofText = buildProofText({ moduleAddress, claimant, nonce: nonce ?? 0 })
        sendJson(res, 200, {
          module: getAddress(moduleAddress),
          claimant: getAddress(claimant),
          nonce: String(nonce ?? 0),
          proofText,
        })
        return
      }

      if (req.method === 'GET' && path === '/api/claim/card.svg') {
        const svg = renderCheckCardSvg({
          platform: url.searchParams.get('platform') ?? 'github',
          target: url.searchParams.get('target') ?? 'unknown',
          amount: url.searchParams.get('amount') ?? '0.00',
          symbol: url.searchParams.get('symbol') ?? 'BNB',
          usd: url.searchParams.get('usd') ?? '',
          status: url.searchParams.get('status') ?? 'PENDING',
          deadline: Number(url.searchParams.get('deadline') ?? 0),
          tokenCount: Number(url.searchParams.get('tokens') ?? 1),
          fullBounty: url.searchParams.get('full') !== '0',
          nowSec: nowSecImpl(),
        })
        res.writeHead(200, {
          'content-type': 'image/svg+xml; charset=utf-8',
          'cache-control': 'public, max-age=30',
          'access-control-allow-origin': '*',
        })
        res.end(svg)
        return
      }

      if (req.method === 'GET' && path.startsWith('/api/claim/module/')) {
        if (!chainClient) return sendJson(res, 503, { error: 'RPC not configured' })
        const addr = path.slice('/api/claim/module/'.length).trim()
        const info = await readModuleImpl(chainClient, addr)
        sendJson(res, 200, info)
        return
      }

      if (req.method === 'GET' && path.startsWith('/api/claim/targets/')) {
        const rest = decodeURIComponent(path.slice('/api/claim/targets/'.length))
        const slash = rest.indexOf('/')
        if (slash <= 0) return sendJson(res, 400, { error: 'use /api/claim/targets/:platform/:handle' })
        const platformRaw = rest.slice(0, slash)
        const targetRaw = rest.slice(slash + 1)
        const target = normalizeTarget(platformRaw, targetRaw)
        const all = chainClient && factoryAddress ? await listModulesImpl(chainClient, factoryAddress) : []
        const matches = all.filter(
          (m) => m.bound && m.platform === target.platformId && m.targetIdHash.toLowerCase() === target.targetIdHash.toLowerCase(),
        )
        const active = matches.filter((m) => m.state === 'PENDING' || m.state === 'CLAIM_REQUESTED')
        const pendingBnbWei = active
          .filter((m) => (m.quoteSymbol || 'BNB') === 'BNB')
          .reduce((acc, m) => acc + BigInt(m.bountyWei), 0n)

        const byQuote = new Map()
        for (const m of active) {
          const sym = m.quoteSymbol || 'BNB'
          const dec = Number(m.quoteDecimals ?? 18)
          const prev = byQuote.get(sym) ?? { wei: 0n, decimals: dec }
          byQuote.set(sym, { wei: prev.wei + BigInt(m.bountyWei), decimals: dec })
        }
        const totalsByQuote = Object.fromEntries(
          [...byQuote.entries()].map(([sym, { wei, decimals }]) => [sym, formatUnits(wei, decimals)]),
        )

        const earliestDeadline = matches
          .filter((m) => m.state === 'PENDING' && m.effectiveDeadline > 0)
          .reduce((min, m) => (min === 0 || m.effectiveDeadline < min ? m.effectiveDeadline : min), 0)
        sendJson(res, 200, {
          ...target,
          totalPendingWei: pendingBnbWei.toString(),
          totalPendingBnb: formatUnits(pendingBnbWei, 18),
          totalsByQuote,
          earliestDeadline,
          moduleCount: matches.length,
          modules: matches,
        })
        return
      }

      if (req.method === 'POST' && path === '/api/claim/attest') {
        if (!attesterPrivateKey) return sendJson(res, 503, { error: 'CLAIM_ATTESTER_PRIVATE_KEY not configured' })
        if (!chainClient) return sendJson(res, 503, { error: 'RPC not configured' })
        const body = await readJsonBody(req)
        const { module: moduleAddress, platform, target: rawTarget, claimant, proofUrl } = body
        if (!isAddress(moduleAddress)) return sendJson(res, 400, { error: 'invalid module address' })
        if (!isAddress(claimant)) return sendJson(res, 400, { error: 'invalid claimant address' })
        if (getAddress(claimant) === getAddress(moduleAddress)) {
          return sendJson(res, 400, { error: 'claimant cannot be the claim module itself' })
        }
        if (factoryAddress) {
          const known = await isFactoryModuleImpl(chainClient, factoryAddress, moduleAddress)
          if (!known) return sendJson(res, 403, { error: 'module is not deployed by the configured GangClaimModuleFactory' })
        }
        const target = normalizeTarget(platform, rawTarget)

        // Read live on-chain module terms & nonce
        const mod = await readModuleImpl(chainClient, moduleAddress)
        if (!mod.bound) return sendJson(res, 400, { error: 'module is not bound to a token yet' })
        if (mod.state !== 'PENDING') return sendJson(res, 409, { error: `module state is ${mod.state}, expected PENDING` })
        if (mod.platform !== target.platformId || mod.targetIdHash.toLowerCase() !== target.targetIdHash.toLowerCase()) {
          return sendJson(res, 400, { error: 'target does not match on-chain module targetIdHash' })
        }
        const now = nowSecImpl()
        if (mod.effectiveDeadline > 0 && now >= mod.effectiveDeadline) {
          return sendJson(res, 409, { error: 'claim deadline has already passed' })
        }

        // Verify public off-chain proof post
        const verified = await verifyProofImpl(
          {
            platform: target.platformSlug,
            target: target.normalized,
            proofUrl,
            moduleAddress: mod.module,
            claimant: getAddress(claimant),
            nonce: mod.claimNonce,
          },
          { fetchImpl },
        )

        const proofUrlHash = hashProofUrl(verified.canonicalUrl)
        const expiresAt = now + Number(attestTtlSeconds)
        const signed = await signClaimAttestation({
          privateKey: attesterPrivateKey,
          chainId,
          moduleAddress: mod.module,
          platformId: target.platformId,
          targetIdHash: target.targetIdHash,
          claimant: getAddress(claimant),
          proofUrlHash,
          expiresAt,
          nonce: mod.claimNonce,
        })

        sendJson(res, 200, {
          module: mod.module,
          claimant: getAddress(claimant),
          verifiedAuthor: verified.verifiedAuthor,
          canonicalProofUrl: verified.canonicalUrl,
          proofUrlHash,
          expiresAt,
          nonce: mod.claimNonce,
          sig: signed.signature,
          attester: signed.attester,
          domain: signed.domain,
          message: signed.message,
        })
        return
      }

      sendJson(res, 404, { error: 'not found' })
    } catch (err) {
      sendJson(res, 400, { error: err?.message ?? 'bad request' })
    }
  })
}
