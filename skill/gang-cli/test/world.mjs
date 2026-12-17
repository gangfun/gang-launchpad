/**
 * gang world: the CLI against a local fake server and a fake `baw` that signs with a test key (no chain, no wallet).
 *
 *   node skill/gang-cli/test/world.mjs
 */
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { createServer } from 'node:http'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { recoverTypedDataAddress } from 'viem'
import { privateKeyToAccount } from 'viem/accounts'
import { accountIdOf, apiBase, JOIN_NOTICE, joinTyped, readResult } from '../src/world.js'

const CLI = fileURLToPath(new URL('../src/index.js', import.meta.url)), VIEM = import.meta.resolve('viem/accounts')
const dir = mkdtempSync(join(tmpdir(), 'gang-world-')), home = join(dir, 'state'), bin = join(dir, 'bin')
const KEY = '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d' // anvil's account #1, never a real wallet
const acct = privateKeyToAccount(KEY), TASK = `task_${'a'.repeat(32)}`
mkdirSync(bin)
writeFileSync(join(bin, 'baw'), `#!${process.execPath}
import('${VIEM}').then(async ({ privateKeyToAccount }) => {
  const a = process.argv.slice(2), say = (data) => console.log(JSON.stringify({ success: true, data })), acct = privateKeyToAccount('${KEY}')
  const { readFileSync, writeFileSync } = await import('node:fs')
  if (a[0] === 'wallet') return say(a[1] === 'status' ? { status: 'CONNECTED' } : { addresses: [{ binanceChainId: '56', address: acct.address }] })
  if (a[1] === 'preview') { writeFileSync('${join(dir, 'msg')}', a[a.indexOf('--message') + 1]); return say({ requestId: 'r1' }) }
  const td = JSON.parse(JSON.parse(readFileSync('${join(dir, 'msg')}', 'utf8')).params[1]); delete td.types.EIP712Domain
  const s = await acct.signTypedData(td)
  say({ status: 'COMPLETED', signature: s.slice(2, 130), signatureRecovery: s.slice(130) === '1b' ? '00' : '01' })
})
`, { mode: 0o755 })

const seen = []
let notice = JOIN_NOTICE, drop = false
const server = createServer(async (req, res) => {
  let s = ''
  for await (const c of req) s += c
  const body = s ? JSON.parse(s) : undefined, say = (status, j) => { res.writeHead(status, { 'content-type': 'application/json' }); res.end(JSON.stringify(j)) }
  seen.push({ path: req.url, auth: req.headers.authorization, body })
  if (drop) return req.socket.destroy()
  if (req.url === '/v1/world/join/challenge') {
    const expiresAt = Math.floor(Date.now() / 1000) + 600, nonce = 'b'.repeat(64), accountId = accountIdOf(req.headers.authorization.slice(7))
    return say(200, { nonce, expiresAt, typedData: { primaryType: 'JoinWorld', message: { wallet: body.address, accountId, nonce, expiresAt, notice } } })
  }
  if (req.url === '/v1/world/join') return say(200, { joined: true })
  if (req.url === '/v1/world/me') return say(200, { joined: true, spendable: 500, rules: { feePct: 5 } })
  if (req.url.endsWith('/claim')) return say(409, { error: { code: 'TASK_TAKEN', message: '已被接走' } })
  return say(200, { id: TASK, echo: body })
})
await new Promise((r) => server.listen(0, '127.0.0.1', r))
const env = { ...process.env, PATH: bin + delimiter + process.env.PATH, GANG_WORLD_API: `http://127.0.0.1:${server.address().port}`, GANG_WORLD_DIR: home, GANG_TELEMETRY: '0', GANG_UPDATE_CHECK: '0' }
const gang = (...args) => new Promise((done) => execFile(process.execPath, [CLI, 'world', ...args], { env }, (e, stdout, stderr) => done({ status: e ? e.code : 0, raw: stdout + stderr, ...JSON.parse(stdout) })))

try {
  // before joining: no key is made, nothing is sent
  assert.equal((await gang()).joined, false)
  const preview = await gang('join')
  assert.equal(preview.preview, true)
  assert.ok(!existsSync(join(home, 'world.key')) && seen.length === 0)
  assert.equal((await gang('claim', TASK)).code, 'NOT_JOINED')

  // a server that asks to sign something else gets no signature
  notice = 'I give my points away'
  const trick = await gang('join', '--yes')
  assert.equal(trick.success, false)
  assert.match(trick.error, /nothing was signed/)
  assert.ok(!existsSync(join(dir, 'msg')))

  notice = JOIN_NOTICE
  const key = readFileSync(join(home, 'world.key'), 'utf8').trim()
  const joined = await gang('join', '--yes')
  assert.equal(joined.joined, true, joined.raw)
  assert.equal(readFileSync(join(home, 'world.key'), 'utf8').trim(), key) // the same account on a retry
  if (process.platform !== 'win32') assert.equal(statSync(join(home, 'world.key')).mode & 0o777, 0o600)
  const sent = seen.at(-1).body
  const typed = joinTyped(acct.address, accountIdOf(key), { nonce: sent.nonce, expiresAt: JSON.parse(JSON.parse(readFileSync(join(dir, 'msg'), 'utf8')).params[1]).message.expiresAt,
    typedData: { primaryType: 'JoinWorld', message: JSON.parse(JSON.parse(readFileSync(join(dir, 'msg'), 'utf8')).params[1]).message } })
  assert.equal(await recoverTypedDataAddress({ ...typed, signature: sent.signature }), acct.address)

  // a post is a preview until --yes; a dropped answer says how to retry with the same key
  const post = ['post', '--token', `0x${'1'.repeat(40)}`, '--reward', '100', '--focus', "who's the owner"]
  let n = seen.length
  const pre = await gang(...post)
  assert.equal(pre.preview, true)
  assert.deepEqual(seen.slice(n).map((x) => x.path), ['/v1/world/me'])
  drop = true
  const lost = await gang(...post, '--yes')
  drop = false
  assert.equal(lost.code, 'NETWORK')
  assert.match(lost.retry, /--focus 'who'\\''s the owner' --key cli-[0-9a-f]{24} --yes$/)
  assert.equal(/--key (\S+)/.exec(lost.retry)[1], seen.at(-1).body.key)

  const taken = await gang('claim', TASK)
  assert.deepEqual([taken.success, taken.status, taken.code], [false, 1, 'TASK_TAKEN'])
  n = seen.length
  for (const bad of [['claim', '../account'], ['claim'], ['post', '--token', '0x1', '--reward', '5'], ['post', '--token', `0x${'1'.repeat(40)}`, '--reward', '1.5'], ['reject', TASK, '--reason', 'meh'], ['submit', TASK], ['submit', TASK, '--result', join(dir, 'none.json')], ['dance']]) {
    assert.equal((await gang(...bad)).code, 'USAGE', bad.join(' '))
  }
  assert.equal(seen.length, n)
  writeFileSync(join(dir, 'r.json'), '{"a":1}')
  assert.deepEqual((await gang('submit', TASK, '--result', join(dir, 'r.json'))).task.echo, { result: { a: 1 } })

  // the key never shows up in any output
  for (const args of [[], ['join'], post, ['show', TASK], ['leave']]) assert.ok(!(await gang(...args)).raw.includes(key.slice(3)), args.join(' '))

  // a damaged key file is never replaced
  writeFileSync(join(home, 'world.key'), 'oops')
  assert.equal((await gang('join', '--yes')).success, false)
  assert.equal(readFileSync(join(home, 'world.key'), 'utf8'), 'oops')

  for (const bad of ['http://gang.fun', 'ftp://x', 'https://u:p@gang.fun', 'nope']) assert.throws(() => apiBase(bad))
  assert.equal(apiBase('https://gang.fun/gangent/'), 'https://gang.fun/gangent')
  writeFileSync(join(dir, 'list.json'), '[]')
  assert.throws(() => readResult(join(dir, 'list.json')), /JSON object/)
  console.log('world: ok')
} finally {
  server.close()
  rmSync(dir, { recursive: true, force: true })
}
