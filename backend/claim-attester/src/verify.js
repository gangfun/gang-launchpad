import { buildProofText, normalizeTarget } from './target.js'

const GITHUB_HOSTS = new Set(['gist.github.com', 'github.com', 'raw.githubusercontent.com'])
const X_HOSTS = new Set(['x.com', 'www.x.com', 'twitter.com', 'www.twitter.com'])
const SQUARE_HOSTS = new Set(['www.binance.com', 'binance.com', 'app.binance.com'])
const FETCH_TIMEOUT_MS = 10_000
const COMMIT_SHA_RE = /^[a-f0-9]{40}$/i

function parseHttpsUrl(raw) {
  let u
  try {
    u = new URL(String(raw ?? '').trim())
  } catch {
    throw new Error('invalid proofUrl: must be a valid https URL')
  }
  if (u.protocol !== 'https:') throw new Error('invalid proofUrl: only https is allowed')
  if (u.username || u.password) throw new Error('invalid proofUrl: credentials not allowed')
  return u
}

function decodeHtmlEntities(s) {
  return String(s ?? '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/<[^>]+>/g, ' ')
    .replace(/\s+/g, ' ')
}

function containsProof(text, { moduleAddress, claimant, nonce }) {
  const expected = buildProofText({ moduleAddress, claimant, nonce }).toLowerCase()
  const hay = decodeHtmlEntities(text).toLowerCase()
  return hay.includes(expected)
}

async function fetchText(fetchImpl, url, headers = {}) {
  const signal = typeof AbortSignal !== 'undefined' && AbortSignal.timeout ? AbortSignal.timeout(FETCH_TIMEOUT_MS) : undefined
  const res = await fetchImpl(url, {
    redirect: 'manual',
    signal,
    headers: { 'user-agent': 'gang-claim-attester/0.1', ...headers },
  })
  if (res.status >= 300 && res.status < 400) {
    throw new Error(`unexpected redirect (${res.status}) while fetching proof`)
  }
  if (!res.ok) throw new Error(`proof fetch failed (${res.status})`)
  return res.text()
}

async function fetchJson(fetchImpl, url, headers = {}) {
  const text = await fetchText(fetchImpl, url, { accept: 'application/json', ...headers })
  return JSON.parse(text)
}

/**
 * Verifies a GitHub Gist or public repository file URL belongs to `normalized` (owner or owner/repo)
 * and contains the exact proof text.
 * Security: repo file proofs MUST live on the repository's official `default_branch` (commit SHAs & non-default
 * branches are rejected so unmerged PR/fork commits can never spoof ownership).
 */
async function verifyGitHub(url, target, expected, fetchImpl, githubToken) {
  if (!GITHUB_HOSTS.has(url.hostname.toLowerCase())) {
    throw new Error('GitHub proofUrl must be on gist.github.com, github.com, or raw.githubusercontent.com')
  }
  const parts = url.pathname.split('/').filter(Boolean)
  const targetOwner = target.normalized.split('/')[0]
  const targetRepo = target.normalized.includes('/') ? target.normalized.split('/')[1] : null
  const ghHeaders = githubToken ? { authorization: `Bearer ${githubToken}` } : {}

  if (url.hostname.toLowerCase() === 'gist.github.com') {
    if (parts.length < 2) throw new Error('invalid GitHub Gist URL')
    const [owner, gistId] = parts
    if (owner.toLowerCase() !== targetOwner) {
      throw new Error(`Gist owner "${owner}" does not match target "${targetOwner}"`)
    }
    if (!/^[a-f0-9]{16,64}$/i.test(gistId)) throw new Error('invalid Gist id')
    const gist = await fetchJson(fetchImpl, `https://api.github.com/gists/${gistId}`, ghHeaders)
    if (gist?.public !== true) throw new Error('GitHub Gist must be public for community review')
    const apiOwner = String(gist?.owner?.login ?? '').toLowerCase()
    if (apiOwner !== targetOwner) throw new Error(`Gist API owner "${apiOwner}" does not match "${targetOwner}"`)
    const files = Object.values(gist?.files ?? {})
    const matched = files.some((f) => containsProof(f?.content ?? '', expected))
    if (!matched) throw new Error('Gist does not contain the exact verification statement')
    return { verifiedAuthor: apiOwner, canonicalUrl: `https://gist.github.com/${apiOwner}/${gistId}` }
  }

  // github.com/<owner>/<repo>/blob/<branch>/<path> or raw.githubusercontent.com/<owner>/<repo>/<branch>/<path>
  let owner
  let repo
  let ref
  let filePath
  if (url.hostname.toLowerCase() === 'github.com') {
    if (parts.length < 5 || parts[2] !== 'blob') {
      throw new Error('GitHub repo proofUrl must be https://github.com/<owner>/<repo>/blob/<default_branch>/<file>')
    }
    owner = parts[0].toLowerCase()
    repo = parts[1].toLowerCase()
    ref = parts[3]
    filePath = parts.slice(4).join('/')
  } else {
    if (parts.length < 4) throw new Error('invalid raw.githubusercontent.com proofUrl')
    owner = parts[0].toLowerCase()
    repo = parts[1].toLowerCase()
    ref = parts[2]
    filePath = parts.slice(3).join('/')
  }

  if (owner !== targetOwner) throw new Error(`repo owner "${owner}" does not match target "${targetOwner}"`)
  if (targetRepo && repo !== targetRepo) throw new Error(`repo "${owner}/${repo}" does not match target "${target.normalized}"`)
  if (COMMIT_SHA_RE.test(ref)) {
    throw new Error('commit SHA refs are not accepted: publish the proof file on the repository default branch')
  }

  // Verify the repository's default_branch via GitHub API and require ref === default_branch
  const repoMeta = await fetchJson(fetchImpl, `https://api.github.com/repos/${owner}/${repo}`, ghHeaders)
  const defaultBranch = String(repoMeta?.default_branch ?? '')
  if (!defaultBranch) throw new Error('could not determine repository default branch')
  if (ref !== defaultBranch) {
    throw new Error(`proof file must be on default branch "${defaultBranch}" (got "${ref}")`)
  }

  const encodedPath = filePath.split('/').map(encodeURIComponent).join('/')
  const contentObj = await fetchJson(
    fetchImpl,
    `https://api.github.com/repos/${owner}/${repo}/contents/${encodedPath}?ref=${encodeURIComponent(defaultBranch)}`,
    ghHeaders,
  )
  if (contentObj?.type !== 'file') throw new Error('GitHub proof path must be a regular file')
  const rawBody =
    contentObj?.encoding === 'base64' && typeof contentObj?.content === 'string'
      ? Buffer.from(contentObj.content.replace(/\s+/g, ''), 'base64').toString('utf8')
      : String(contentObj?.content ?? '')
  if (!containsProof(rawBody, expected)) throw new Error('GitHub file does not contain the exact verification statement')
  const canonicalUrl = `https://github.com/${owner}/${repo}/blob/${defaultBranch}/${filePath}`
  return { verifiedAuthor: targetRepo ? `${owner}/${repo}` : owner, canonicalUrl }
}

/**
 * Verifies an X (Twitter) public post via official publish.twitter.com oEmbed.
 */
async function verifyX(url, target, expected, fetchImpl) {
  if (!X_HOSTS.has(url.hostname.toLowerCase())) {
    throw new Error('X proofUrl must be on x.com or twitter.com')
  }
  const parts = url.pathname.split('/').filter(Boolean)
  if (parts.length < 3 || parts[1].toLowerCase() !== 'status' || !/^\d{5,25}$/.test(parts[2])) {
    throw new Error('X proofUrl must be https://x.com/<handle>/status/<post_id>')
  }
  const pathHandle = parts[0].toLowerCase()
  if (pathHandle !== target.normalized) {
    throw new Error(`X handle "@${pathHandle}" does not match target "@${target.normalized}"`)
  }
  const canonicalUrl = `https://x.com/${pathHandle}/status/${parts[2]}`
  const oembedUrl = `https://publish.twitter.com/oembed?omit_script=1&url=${encodeURIComponent(canonicalUrl)}`
  const data = await fetchJson(fetchImpl, oembedUrl)
  const authorUrl = String(data?.author_url ?? '').trim().replace(/\/+$/, '').toLowerCase()
  const validAuthorUrls = new Set([`https://twitter.com/${target.normalized}`, `https://x.com/${target.normalized}`])
  if (!validAuthorUrls.has(authorUrl)) {
    throw new Error(`X oEmbed author "${authorUrl}" does not match target "@${target.normalized}"`)
  }
  if (!containsProof(data?.html ?? '', expected)) {
    throw new Error('X post does not contain the exact verification statement')
  }
  return { verifiedAuthor: target.normalized, canonicalUrl }
}

/**
 * Verifies a public Binance Square post via a configured structured content-detail endpoint
 * (`BINANCE_SQUARE_DETAIL_API`, e.g. `https://square-indexer.internal/post/{postId}`).
 * Note: Binance Square's official OpenAPI (`/pgc/openApi/content/add`) is publish-only and does not expose a
 * public unauthenticated `content/detail` read endpoint, so automatic Square attestation requires an operator-configured
 * structured reader endpoint; X and GitHub work out of the box.
 * Security: NEVER checks `@handle` in post body HTML (which any stranger could spoof by mentioning the target).
 */
async function verifyBinanceSquare(url, target, expected, fetchImpl, squareDetailApi) {
  if (!SQUARE_HOSTS.has(url.hostname.toLowerCase())) {
    throw new Error('Binance Square proofUrl must be on binance.com')
  }
  const match = url.pathname.match(/\/square\/post\/(\d{6,25})/i)
  if (!match) {
    throw new Error('Binance Square proofUrl must include /square/post/<post_id>')
  }
  const tpl = String(squareDetailApi ?? '').trim()
  if (!tpl) {
    throw new Error(
      'Binance Square auto-verification is not enabled (Binance Square OpenAPI is publish-only; configure BINANCE_SQUARE_DETAIL_API or verify via X / GitHub)',
    )
  }
  const postId = match[1]
  const apiUrl = tpl.includes('{postId}') ? tpl.replaceAll('{postId}', encodeURIComponent(postId)) : `${tpl}${encodeURIComponent(postId)}`
  let parsedApi
  try {
    parsedApi = new URL(apiUrl)
  } catch {
    throw new Error('BINANCE_SQUARE_DETAIL_API must produce a valid http(s) URL')
  }
  if (parsedApi.protocol !== 'https:' && parsedApi.protocol !== 'http:') {
    throw new Error('BINANCE_SQUARE_DETAIL_API must use http or https')
  }
  const json = await fetchJson(fetchImpl, parsedApi.toString())
  const post = json?.data ?? json
  const authorCandidates = [
    post?.author?.username,
    post?.author?.squareUid,
    post?.username,
    post?.squareUid,
  ]
    .filter((v) => typeof v === 'string' && v.trim() !== '')
    .map((v) => v.trim().replace(/^@+/, '').toLowerCase())

  if (!authorCandidates.includes(target.normalized)) {
    throw new Error(`Binance Square post ${postId} structured author does not match target "${target.normalized}"`)
  }
  const postBody = [post?.body, post?.content, post?.bodyTextOnly, post?.title].filter((v) => typeof v === 'string').join('\n')
  if (!containsProof(postBody, expected)) {
    throw new Error('Binance Square post does not contain the exact verification statement')
  }
  return { verifiedAuthor: target.normalized, canonicalUrl: `https://www.binance.com/en/square/post/${postId}` }
}

export async function verifyPublicProof(
  { platform, target: rawTarget, proofUrl, moduleAddress, claimant, nonce },
  {
    fetchImpl = globalThis.fetch,
    githubToken = process.env.GITHUB_TOKEN,
    squareDetailApi = process.env.BINANCE_SQUARE_DETAIL_API,
  } = {},
) {
  if (typeof fetchImpl !== 'function') throw new Error('fetch implementation required')
  const target = normalizeTarget(platform, rawTarget)
  const url = parseHttpsUrl(proofUrl)
  const expected = { moduleAddress, claimant, nonce }

  if (target.platformId === 1) return verifyX(url, target, expected, fetchImpl)
  if (target.platformId === 2) return verifyGitHub(url, target, expected, fetchImpl, githubToken)
  if (target.platformId === 3) return verifyBinanceSquare(url, target, expected, fetchImpl, squareDetailApi)
  throw new Error(`unsupported platform ${target.platformId}`)
}
