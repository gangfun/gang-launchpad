import test from 'node:test'
import assert from 'node:assert/strict'
import { keccak256, toHex, verifyTypedData } from 'viem'
import { privateKeyToAccount } from 'viem/accounts'
import { buildProofText, hashProofUrl, normalizeTarget } from '../src/target.js'
import { verifyPublicProof } from '../src/verify.js'
import { buildDomain, CLAIM_TYPES, signClaimAttestation } from '../src/signer.js'
import { renderCheckCardSvg } from '../src/card.js'
import { createAttesterServer } from '../src/server.js'

const TEST_PK = '0x0000000000000000000000000000000000000000000000000000000000a11e57'
const MODULE_ADDR = '0x1111111111111111111111111111111111111111'
const CLAIMANT_ADDR = '0x2222222222222222222222222222222222222222'

test('normalizeTarget matches Solidity keccak256("platform:normalized")', () => {
  const gh = normalizeTarget('github', 'https://github.com/OpenClaw/OpenClaw.git')
  assert.equal(gh.platformId, 2)
  assert.equal(gh.normalized, 'openclaw/openclaw')
  assert.equal(gh.targetIdHash, keccak256(toHex('2:openclaw/openclaw')))

  const x = normalizeTarget('twitter', '@CZ_Binance')
  assert.equal(x.platformId, 1)
  assert.equal(x.normalized, 'cz_binance')
  assert.equal(x.targetIdHash, keccak256(toHex('1:cz_binance')))

  const sq = normalizeTarget('binance-square', '@Square_KOL.1')
  assert.equal(sq.platformId, 3)
  assert.equal(sq.normalized, 'square_kol.1')
  assert.equal(sq.targetIdHash, keccak256(toHex('3:square_kol.1')))

  assert.throws(() => normalizeTarget('github', '../etc/passwd'))
  assert.throws(() => normalizeTarget('x', 'invalid-handle-with-dash'))
})

test('verifyPublicProof blocks SSRF, PR commit SHAs, and Binance Square @mention spoofing', async () => {
  const proof = buildProofText({ moduleAddress: MODULE_ADDR, claimant: CLAIMANT_ADDR, nonce: 0 })

  // 1. SSRF / arbitrary host blocked
  await assert.rejects(
    () =>
      verifyPublicProof(
        {
          platform: 'github',
          target: 'openclaw/openclaw',
          proofUrl: 'https://evil.example.com/openclaw/openclaw/blob/main/PROOF.txt',
          moduleAddress: MODULE_ADDR,
          claimant: CLAIMANT_ADDR,
          nonce: 0,
        },
        { fetchImpl: async () => new Response(proof, { status: 200 }) },
      ),
    /must be on gist\.github\.com/,
  )

  // 2. GitHub PR/fork commit SHA blocked!
  await assert.rejects(
    () =>
      verifyPublicProof(
        {
          platform: 'github',
          target: 'openclaw/openclaw',
          proofUrl: 'https://github.com/openclaw/openclaw/blob/0123456789abcdef0123456789abcdef01234567/PROOF.txt',
          moduleAddress: MODULE_ADDR,
          claimant: CLAIMANT_ADDR,
          nonce: 0,
        },
        { fetchImpl: async () => new Response(proof, { status: 200 }) },
      ),
    /commit SHA refs are not accepted/,
  )

  // 3. GitHub non-default branch blocked, default_branch accepted
  const ghFetch = async (u) => {
    if (u === 'https://api.github.com/repos/openclaw/openclaw') {
      return new Response(JSON.stringify({ default_branch: 'main' }), { status: 200 })
    }
    if (u === 'https://api.github.com/repos/openclaw/openclaw/contents/PROOF.txt?ref=main') {
      return new Response(
        JSON.stringify({ type: 'file', encoding: 'base64', content: Buffer.from(proof).toString('base64') }),
        { status: 200 },
      )
    }
    return new Response('not found', { status: 404 })
  }

  await assert.rejects(
    () =>
      verifyPublicProof(
        {
          platform: 'github',
          target: 'openclaw/openclaw',
          proofUrl: 'https://github.com/openclaw/openclaw/blob/attacker-branch/PROOF.txt',
          moduleAddress: MODULE_ADDR,
          claimant: CLAIMANT_ADDR,
          nonce: 0,
        },
        { fetchImpl: ghFetch },
      ),
    /must be on default branch "main"/,
  )

  const repoRes = await verifyPublicProof(
    {
      platform: 'github',
      target: 'openclaw/openclaw',
      proofUrl: 'https://github.com/openclaw/openclaw/blob/main/PROOF.txt',
      moduleAddress: MODULE_ADDR,
      claimant: CLAIMANT_ADDR,
      nonce: 0,
    },
    { fetchImpl: ghFetch },
  )
  assert.equal(repoRes.verifiedAuthor, 'openclaw/openclaw')

  // 4. GitHub Gist verification: secret gist rejected, public gist accepted
  await assert.rejects(
    () =>
      verifyPublicProof(
        {
          platform: 'github',
          target: 'openclaw/openclaw',
          proofUrl: 'https://gist.github.com/openclaw/0123456789abcdef0123456789abcdef',
          moduleAddress: MODULE_ADDR,
          claimant: CLAIMANT_ADDR,
          nonce: 0,
        },
        {
          fetchImpl: async () =>
            new Response(
              JSON.stringify({ public: false, owner: { login: 'OpenClaw' }, files: { 'proof.txt': { content: proof } } }),
              { status: 200 },
            ),
        },
      ),
    /must be public/,
  )

  const gistRes = await verifyPublicProof(
    {
      platform: 'github',
      target: 'openclaw/openclaw',
      proofUrl: 'https://gist.github.com/openclaw/0123456789abcdef0123456789abcdef',
      moduleAddress: MODULE_ADDR,
      claimant: CLAIMANT_ADDR,
      nonce: 0,
    },
    {
      fetchImpl: async (u) => {
        assert.equal(u, 'https://api.github.com/gists/0123456789abcdef0123456789abcdef')
        return new Response(
          JSON.stringify({ public: true, owner: { login: 'OpenClaw' }, files: { 'proof.txt': { content: proof } } }),
          { status: 200 },
        )
      },
    },
  )
  assert.equal(gistRes.verifiedAuthor, 'openclaw')

  // 5. X oEmbed verification: spoofed host rejected, exact twitter.com/x.com accepted
  await assert.rejects(
    () =>
      verifyPublicProof(
        {
          platform: 'x',
          target: 'alice_ai',
          proofUrl: 'https://x.com/alice_ai/status/1899999999999999999',
          moduleAddress: MODULE_ADDR,
          claimant: CLAIMANT_ADDR,
          nonce: 0,
        },
        {
          fetchImpl: async () =>
            new Response(
              JSON.stringify({ author_url: 'https://evil.example/alice_ai', html: `<blockquote><p>${proof}</p></blockquote>` }),
              { status: 200 },
            ),
        },
      ),
    /oEmbed author/,
  )
  const xRes = await verifyPublicProof(
    {
      platform: 'x',
      target: 'alice_ai',
      proofUrl: 'https://x.com/alice_ai/status/1899999999999999999',
      moduleAddress: MODULE_ADDR,
      claimant: CLAIMANT_ADDR,
      nonce: 0,
    },
    {
      fetchImpl: async (u) => {
        assert.ok(u.startsWith('https://publish.twitter.com/oembed?'))
        return new Response(
          JSON.stringify({ author_url: 'https://twitter.com/alice_ai', html: `<blockquote><p>${proof}</p></blockquote>` }),
          { status: 200 },
        )
      },
    },
  )
  assert.equal(xRes.verifiedAuthor, 'alice_ai')

  // 6. Binance Square: fails cleanly if BINANCE_SQUARE_DETAIL_API is unconfigured; rejects @mention spoofing when configured
  await assert.rejects(
    () =>
      verifyPublicProof(
        {
          platform: 'square',
          target: 'bnb_creator',
          proofUrl: 'https://www.binance.com/en/square/post/123456789012',
          moduleAddress: MODULE_ADDR,
          claimant: CLAIMANT_ADDR,
          nonce: 0,
        },
        { fetchImpl: async () => new Response('{}', { status: 200 }), squareDetailApi: '' },
      ),
    /BINANCE_SQUARE_DETAIL_API/,
  )

  await assert.rejects(
    () =>
      verifyPublicProof(
        {
          platform: 'square',
          target: 'bnb_creator',
          proofUrl: 'https://www.binance.com/en/square/post/123456789012',
          moduleAddress: MODULE_ADDR,
          claimant: CLAIMANT_ADDR,
          nonce: 0,
        },
        {
          squareDetailApi: 'https://square-reader.example/post/{postId}',
          fetchImpl: async () =>
            new Response(
              JSON.stringify({
                data: {
                  author: { username: 'evil_stranger' },
                  authorName: 'bnb_creator',
                  body: `@bnb_creator ${proof}`,
                },
              }),
              { status: 200 },
            ),
        },
      ),
    /structured author does not match/,
  )

  // 7. Binance Square: real structured author accepted when reader endpoint is configured
  const sqRes = await verifyPublicProof(
    {
      platform: 'square',
      target: 'bnb_creator',
      proofUrl: 'https://www.binance.com/en/square/post/123456789012',
      moduleAddress: MODULE_ADDR,
      claimant: CLAIMANT_ADDR,
      nonce: 0,
    },
    {
      squareDetailApi: 'https://square-reader.example/post/{postId}',
      fetchImpl: async (u) => {
        assert.equal(u, 'https://square-reader.example/post/123456789012')
        return new Response(
          JSON.stringify({
            data: {
              author: { username: 'BNB_Creator' },
              body: proof,
            },
          }),
          { status: 200 },
        )
      },
    },
  )
  assert.equal(sqRes.verifiedAuthor, 'bnb_creator')
})

test('signClaimAttestation produces valid EIP-712 signature matching GangClaimModule domain', async () => {
  const target = normalizeTarget('github', 'openclaw/openclaw')
  const proofUrlHash = hashProofUrl('https://gist.github.com/openclaw/0123456789abcdef0123456789abcdef')
  const signed = await signClaimAttestation({
    privateKey: TEST_PK,
    chainId: 56,
    moduleAddress: MODULE_ADDR,
    platformId: target.platformId,
    targetIdHash: target.targetIdHash,
    claimant: CLAIMANT_ADDR,
    proofUrlHash,
    expiresAt: 1_900_000_000,
    nonce: 0,
  })
  const account = privateKeyToAccount(TEST_PK)
  assert.equal(signed.attester, account.address)
  const valid = await verifyTypedData({
    address: account.address,
    domain: buildDomain(56, MODULE_ADDR),
    types: CLAIM_TYPES,
    primaryType: 'ClaimAttestation',
    message: {
      module: MODULE_ADDR,
      platform: target.platformId,
      targetIdHash: target.targetIdHash,
      claimant: CLAIMANT_ADDR,
      proofUrlHash,
      expiresAt: 1_900_000_000n,
      nonce: 0n,
    },
    signature: signed.signature,
  })
  assert.equal(valid, true)
})

test('renderCheckCardSvg escapes XML special chars and renders check details', () => {
  const svg = renderCheckCardSvg({
    platform: 'x',
    target: 'alice<script>',
    amount: '18.64',
    symbol: 'BNB',
    usd: '11,200',
    status: 'PENDING',
    deadline: 1_800_000_000 + 3 * 86400 + 14 * 3600,
    nowSec: 1_800_000_000,
  })
  assert.ok(svg.includes('<svg'))
  assert.ok(svg.includes('18.64 BNB'))
  assert.ok(svg.includes('3D 14H LEFT'))
  assert.ok(!svg.includes('<script>'))
  assert.ok(svg.includes('&lt;script&gt;'))
})

test('HTTP server separates multi-quote totals, enforces factory membership, and signs valid attestations', async () => {
  const target = normalizeTarget('github', 'openclaw/openclaw')
  const bnbModule = {
    module: MODULE_ADDR,
    bound: true,
    token: '0x333333333333333333333333333333333333abcd',
    tokenSymbol: 'CLAW',
    quoteSymbol: 'BNB',
    quoteDecimals: 18,
    platform: 2,
    targetIdHash: target.targetIdHash,
    creatorBps: 0,
    fullBounty: true,
    state: 'PENDING',
    effectiveDeadline: 1_900_000_000,
    claimNonce: '0',
    bountyWei: '1500000000000000000',
    bountyFormatted: '1.5',
  }
  const usd1Module = {
    ...bnbModule,
    module: '0x5555555555555555555555555555555555555555',
    quoteSymbol: 'USD1',
    bountyWei: '500000000000000000000',
    bountyFormatted: '500',
  }

  const server = createAttesterServer({
    attesterPrivateKey: TEST_PK,
    chainId: 56,
    factoryAddress: '0x4444444444444444444444444444444444444444',
    chainClient: {},
    readModuleImpl: async () => bnbModule,
    listModulesImpl: async () => [bnbModule, usd1Module],
    isFactoryModuleImpl: async (_c, _f, addr) => addr.toLowerCase() === MODULE_ADDR.toLowerCase(),
    verifyProofImpl: async () => ({
      verifiedAuthor: 'openclaw',
      canonicalUrl: 'https://gist.github.com/openclaw/0123456789abcdef0123456789abcdef',
    }),
    nowSecImpl: () => 1_800_000_000,
  })

  await new Promise((resolve) => server.listen(0, resolve))
  const port = server.address().port
  const base = `http://127.0.0.1:${port}`

  try {
    // 1. Aggregated multi-quote target keeps totalPendingBnb pure and exposes totalsByQuote
    const agg = await fetch(`${base}/api/claim/targets/github/openclaw/openclaw`).then((r) => r.json())
    assert.equal(agg.moduleCount, 2)
    assert.equal(agg.totalPendingBnb, '1.5')
    assert.deepEqual(agg.totalsByQuote, { BNB: '1.5', USD1: '500' })

    // 2. Rejects unknown (non-factory) module
    const badMod = await fetch(`${base}/api/claim/attest`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        module: '0x9999999999999999999999999999999999999999',
        platform: 'github',
        target: 'openclaw/openclaw',
        claimant: CLAIMANT_ADDR,
        proofUrl: 'https://gist.github.com/openclaw/0123456789abcdef0123456789abcdef',
      }),
    })
    assert.equal(badMod.status, 403)

    // 3. Rejects claimant === module
    const selfClaim = await fetch(`${base}/api/claim/attest`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        module: MODULE_ADDR,
        platform: 'github',
        target: 'openclaw/openclaw',
        claimant: MODULE_ADDR,
        proofUrl: 'https://gist.github.com/openclaw/0123456789abcdef0123456789abcdef',
      }),
    })
    assert.equal(selfClaim.status, 400)

    // 4. Valid attest succeeds
    const att = await fetch(`${base}/api/claim/attest`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        module: MODULE_ADDR,
        platform: 'github',
        target: 'openclaw/openclaw',
        claimant: CLAIMANT_ADDR,
        proofUrl: 'https://gist.github.com/openclaw/0123456789abcdef0123456789abcdef',
      }),
    }).then((r) => r.json())
    assert.ok(att.sig.startsWith('0x'))
    assert.equal(att.expiresAt, 1_800_001_800)
  } finally {
    server.close()
  }
})
