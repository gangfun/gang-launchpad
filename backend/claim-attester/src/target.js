import { getAddress, isAddress, keccak256, toHex } from 'viem'

export const PLATFORMS = {
  x: { id: 1, slug: 'x', label: 'X' },
  twitter: { id: 1, slug: 'x', label: 'X' },
  github: { id: 2, slug: 'github', label: 'GitHub' },
  square: { id: 3, slug: 'square', label: 'Binance Square' },
  'binance-square': { id: 3, slug: 'square', label: 'Binance Square' },
  binance_square: { id: 3, slug: 'square', label: 'Binance Square' },
}

export const PLATFORM_BY_ID = {
  1: { id: 1, slug: 'x', label: 'X' },
  2: { id: 2, slug: 'github', label: 'GitHub' },
  3: { id: 3, slug: 'square', label: 'Binance Square' },
}

export function resolvePlatform(input) {
  if (typeof input === 'number' && PLATFORM_BY_ID[input]) return PLATFORM_BY_ID[input]
  const key = String(input ?? '').trim().toLowerCase()
  if (PLATFORM_BY_ID[Number(key)]) return PLATFORM_BY_ID[Number(key)]
  const found = PLATFORMS[key]
  if (!found) throw new Error(`unsupported platform "${input}": use x, github, or square`)
  return found
}

/**
 * Canonical target normalization matching GangClaimModule's `targetIdHash`:
 *   targetIdHash = keccak256(utf8("${platformId}:${normalized}"))
 */
export function normalizeTarget(platformInput, rawTarget) {
  const plat = resolvePlatform(platformInput)
  let s = String(rawTarget ?? '').trim()
  if (plat.id === 1) {
    s = s.replace(/^https?:\/\/(www\.)?(x\.com|twitter\.com)\//i, '').split(/[/?#]/)[0]
    s = s.replace(/^@+/, '').toLowerCase()
    if (!/^[a-z0-9_]{1,15}$/.test(s)) {
      throw new Error(`invalid X handle "${rawTarget}": expected 1-15 letters, digits, or _`)
    }
  } else if (plat.id === 2) {
    s = s.replace(/^https?:\/\/(www\.)?github\.com\//i, '').replace(/\.git$/i, '').replace(/^\/+|\/+$/g, '')
    const parts = s.split('/').filter(Boolean)
    if (parts.length < 1 || parts.length > 2) {
      throw new Error(`invalid GitHub target "${rawTarget}": use "owner/repo" or "username"`)
    }
    for (const p of parts) {
      if (!/^[a-zA-Z0-9._-]{1,100}$/.test(p) || p === '.' || p === '..') {
        throw new Error(`invalid GitHub target "${rawTarget}"`)
      }
    }
    s = parts.join('/').toLowerCase()
  } else if (plat.id === 3) {
    s = s.replace(/^@+/, '').toLowerCase()
    if (!/^[a-z0-9_.-]{2,40}$/.test(s)) {
      throw new Error(`invalid Binance Square target "${rawTarget}": expected 2-40 chars (a-z, 0-9, _, ., -)`)
    }
  }
  const canonical = `${plat.id}:${s}`
  return {
    platformId: plat.id,
    platformSlug: plat.slug,
    platformLabel: plat.label,
    normalized: s,
    canonical,
    targetIdHash: keccak256(toHex(canonical)),
  }
}

/**
 * Standard public verification string the target posts on X / GitHub / Binance Square.
 */
export function buildProofText({ moduleAddress, claimant, nonce }) {
  if (!isAddress(moduleAddress)) throw new Error('invalid moduleAddress')
  if (!isAddress(claimant)) throw new Error('invalid claimant address')
  const n = BigInt(nonce ?? 0)
  if (n < 0n) throw new Error('invalid nonce')
  return `Claiming Gang bounty for ${getAddress(moduleAddress)} to ${getAddress(claimant)} (nonce ${n.toString()})`
}

export function hashProofUrl(proofUrl) {
  const clean = String(proofUrl ?? '').trim()
  if (!clean) throw new Error('empty proofUrl')
  return keccak256(toHex(clean))
}
