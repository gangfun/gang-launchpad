import { useCallback, useEffect, useState } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { useQuery } from '@tanstack/react-query'
import { api, bnb, short } from '../api.js'
import { useT } from '../i18n.jsx'
import Win from '../components/Win.jsx'

const TARGET_CHAIN_ID = Number(import.meta.env.VITE_CHAIN_ID || 56)
const PREGATE_VAULT =
  import.meta.env.VITE_PREGATE_VAULT ||
  (TARGET_CHAIN_ID === 97 ? '0x07Fa95c32fb08a229393229794B4E3e21c547D80' : '0x6756EF4EcC9865e63712CE5b5f4add91c1Ec7386')
const PAD3 = import.meta.env.VITE_PAD3 || '0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29'
const RPC_URL = import.meta.env.VITE_BSC_RPC || 'https://bsc-dataseed.binance.org'
const TARGET_CHAIN_HEX = `0x${TARGET_CHAIN_ID.toString(16)}`
const TARGET_CHAIN_NAME = TARGET_CHAIN_ID === 97 ? 'BSC Testnet (97)' : 'BNB Smart Chain (56)'

const SEL_WBNB = '0x8d72647e'
const SEL_ARENA_OF_TOKEN = '0x441e4da7'
const SEL_POOLS = '0xa4063dbc'
const SEL_PREVIEW_USER = '0x92054721'
const SEL_AGENT_OPEN_AT = '0xfa740b09'
const SEL_CURVES = '0x2cc3dc6e'
const SEL_DEPOSIT_BNB = '0x4aa6e1c1'
const SEL_CANCEL = '0x4c33fe94'
const SEL_EXECUTE = '0x3b89bb86'
const SEL_CLAIM = '0xdf8de3e7'
const SEL_EXIT = '0x622653b5'

const STATES = ['IDLE', 'QUEUING', 'EXECUTED', 'REFUND_ONLY']
const LOCK_BEFORE_OPEN = 30
const EXEC_GRACE = 300

function pad32(hex) {
  return hex.replace(/^0x/i, '').toLowerCase().padStart(64, '0')
}

function wordBigInt(hex, index) {
  const clean = hex.replace(/^0x/i, '')
  const slice = clean.slice(index * 64, (index + 1) * 64)
  return slice ? BigInt(`0x${slice}`) : 0n
}

function wordAddr(hex, index) {
  const clean = hex.replace(/^0x/i, '')
  const slice = clean.slice(index * 64 + 24, (index + 1) * 64)
  return slice ? `0x${slice}` : '0x0000000000000000000000000000000000000000'
}

function weiToNum(w) {
  return Number(w) / 1e18
}

function parseBnbToWeiHex(input) {
  const clean = String(input ?? '').trim()
  if (!/^\d+(\.\d{1,18})?$/.test(clean)) throw new Error('Invalid BNB amount')
  const [whole, frac = ''] = clean.split('.')
  const wei = BigInt(whole) * 10n ** 18n + BigInt(frac.padEnd(18, '0'))
  if (wei <= 0n) throw new Error('Amount must be > 0')
  return `0x${wei.toString(16)}`
}

async function ethCall(to, data) {
  const res = await fetch(RPC_URL, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_call', params: [{ to, data }, 'latest'] }),
  }).then((r) => r.json())
  if (res.error) throw new Error(res.error.message || 'eth_call failed')
  return res.result || '0x'
}

function formatTimer(targetSec, nowSec) {
  if (!targetSec) return '—'
  const rem = targetSec - nowSec
  if (rem <= 0) return 'GATE OPEN'
  const m = Math.floor(rem / 60)
  const s = rem % 60
  return `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`
}

export default function Glasshouse() {
  const { t } = useT()
  const navigate = useNavigate()
  const { token: routeToken } = useParams()
  const [tokenInput, setTokenInput] = useState(routeToken || '')
  const [nowSec, setNowSec] = useState(() => Math.floor(Date.now() / 1000))
  const [wallet, setWallet] = useState('')
  const [depositAmt, setDepositAmt] = useState('0.2')
  const [busy, setBusy] = useState(false)
  const [txMsg, setTxMsg] = useState('')
  const [errMsg, setErrMsg] = useState('')

  useEffect(() => {
    const id = setInterval(() => setNowSec(Math.floor(Date.now() / 1000)), 1000)
    return () => clearInterval(id)
  }, [])

  useEffect(() => {
    if (routeToken) setTokenInput(routeToken)
    setTxMsg('')
    setErrMsg('')
  }, [routeToken])

  const recentTokens = useQuery({
    queryKey: ['tokens', 'new', 'glasshouse'],
    queryFn: () => api.tokens('new', { limit: 24, offset: 0 }),
    refetchInterval: 20_000,
  })

  const validToken = /^0x[0-9a-fA-F]{40}$/.test(routeToken || '') ? routeToken : ''

  const fetchTokenState = useCallback(async () => {
    if (!validToken) return null
    const [openHex, curveHex, arenaHex] = await Promise.all([
      ethCall(PAD3, SEL_AGENT_OPEN_AT + pad32(validToken)),
      ethCall(PAD3, SEL_CURVES + pad32(validToken)),
      ethCall(PAD3, SEL_ARENA_OF_TOKEN + pad32(validToken)).catch(() => '0x'),
    ])
    const openAt = Number(wordBigInt(openHex, 0))
    const arenaId = Number(wordBigInt(arenaHex, 0))
    const realQuote = wordBigInt(curveHex, 2)
    const gradAmt = wordBigInt(curveHex, 4)
    const graduated = wordBigInt(curveHex, 6) !== 0n
    const quote = wordAddr(curveHex, 1)

    let pool = null
    let user = null
    let vaultWbnb = ''
    if (PREGATE_VAULT && /^0x[0-9a-fA-F]{40}$/.test(PREGATE_VAULT)) {
      const [pHex, wbnbHex] = await Promise.all([
        ethCall(PREGATE_VAULT, SEL_POOLS + pad32(validToken)),
        ethCall(PREGATE_VAULT, SEL_WBNB),
      ])
      vaultWbnb = wordAddr(wbnbHex, 0).toLowerCase()
      const stIdx = Number(wordBigInt(pHex, 0))
      pool = {
        state: STATES[stIdx] || 'IDLE',
        quote: wordAddr(pHex, 1),
        openAt: Number(wordBigInt(pHex, 2)),
        depositorCount: Number(wordBigInt(pHex, 3)),
        totalDeposited: wordBigInt(pHex, 4),
        totalSpent: wordBigInt(pHex, 5),
        overflowRefund: wordBigInt(pHex, 6),
        sharesRemaining: wordBigInt(pHex, 7),
        tokensRemaining: wordBigInt(pHex, 8),
      }
      if (wallet && /^0x[0-9a-fA-F]{40}$/.test(wallet)) {
        const uHex = await ethCall(PREGATE_VAULT, SEL_PREVIEW_USER + pad32(validToken) + pad32(wallet))
        user = {
          deposited: wordBigInt(uHex, 0),
          shares: wordBigInt(uHex, 1),
          estTokens: wordBigInt(uHex, 2),
          estOverflow: wordBigInt(uHex, 3),
          canCancel: wordBigInt(uHex, 4) !== 0n,
          canExitOnCurve: wordBigInt(uHex, 5) !== 0n,
          canClaimTokens: wordBigInt(uHex, 6) !== 0n,
        }
      }
    }
    return { token: validToken, openAt, arenaId, realQuote, gradAmt, graduated, quote, vaultWbnb, pool, user }
  }, [validToken, wallet])

  const liveQuery = useQuery({
    queryKey: ['glasshouse', validToken, wallet],
    queryFn: fetchTokenState,
    enabled: Boolean(validToken),
    refetchInterval: 8_000,
  })

  const d = liveQuery.data
  const curvePct = d && d.gradAmt > 0n ? Math.min(100, (weiToNum(d.realQuote) / weiToNum(d.gradAmt)) * 100) : 0
  const queuedBnb = d?.pool?.state === 'QUEUING' ? weiToNum(d.pool.totalDeposited) : 0
  const queuePct = d && d.gradAmt > 0n ? Math.min(100 - curvePct, (queuedBnb / weiToNum(d.gradAmt)) * 100) : 0
  const combinedPct = d && d.gradAmt > 0n ? ((weiToNum(d.realQuote) + queuedBnb) / weiToNum(d.gradAmt)) * 100 : 0
  const inLock = Boolean(d?.openAt && nowSec < d.openAt && d.openAt - nowSec <= LOCK_BEFORE_OPEN)
  const isWbnbQuote = !d?.vaultWbnb || d.quote.toLowerCase() === d.vaultWbnb
  const canShowExecute = Boolean(
    d?.openAt > 0
      && d.pool?.state === 'QUEUING'
      && d.pool.totalDeposited > 0n
      && !d.graduated
      && nowSec >= d.openAt
      && nowSec < d.openAt + EXEC_GRACE,
  )

  const connectWallet = async () => {
    setErrMsg('')
    if (!window.ethereum) return setErrMsg('No BSC browser wallet detected.')
    try {
      const accounts = await window.ethereum.request({ method: 'eth_requestAccounts' })
      if (accounts?.[0]) setWallet(accounts[0])
    } catch (e) {
      setErrMsg(e?.message || 'Wallet connection rejected')
    }
  }

  const sendVaultTx = async ({ data, value = '0x0', label }) => {
    setErrMsg('')
    setTxMsg('')
    if (!PREGATE_VAULT) return setErrMsg('VITE_PREGATE_VAULT is not configured yet.')
    if (!window.ethereum) return setErrMsg('No BSC browser wallet detected.')
    setBusy(true)
    try {
      const currentChain = await window.ethereum.request({ method: 'eth_chainId' })
      if (String(currentChain || '').toLowerCase() !== TARGET_CHAIN_HEX) {
        try {
          await window.ethereum.request({ method: 'wallet_switchEthereumChain', params: [{ chainId: TARGET_CHAIN_HEX }] })
        } catch {
          setErrMsg(`Please switch your wallet to ${TARGET_CHAIN_NAME} first.`)
          return
        }
      }
      const accounts = await window.ethereum.request({ method: 'eth_requestAccounts' })
      const from = accounts[0]
      if (!wallet) setWallet(from)
      const txHash = await window.ethereum.request({
        method: 'eth_sendTransaction',
        params: [{ from, to: PREGATE_VAULT, data, value }],
      })
      setTxMsg(`${label} sent: ${txHash}`)
      setTimeout(() => liveQuery.refetch(), 4000)
    } catch (e) {
      setErrMsg(e?.message || `${label} failed`)
    } finally {
      setBusy(false)
    }
  }

  const onInspect = (e) => {
    e.preventDefault()
    const clean = tokenInput.trim()
    if (/^0x[0-9a-fA-F]{40}$/.test(clean)) navigate(`/glasshouse/${clean}`)
  }

  return (
    <main className="wrap claim-page">
      <section className="hero claim-hero">
        <span className="tag">{t('gh_tag')}</span>
        <h1>{t('gh_title')}</h1>
        <p>{t('gh_sub')}</p>

        <form className="claim-lookup" onSubmit={onInspect}>
          <input
            value={tokenInput}
            onChange={(e) => setTokenInput(e.target.value)}
            placeholder={t('gh_input_ph')}
            aria-label="token address"
          />
          <button type="submit" className="claim-go">{t('gh_open_btn')}</button>
        </form>
      </section>

      {validToken && d && (
        <section className="check-card">
          <div className="check-top">
            <div className="check-brand">
              <span className="sq" />
              <span>GLASSHOUSE // PRE-GATE VAULT · {short(validToken)}</span>
            </div>
            <div className="check-badges">
              {combinedPct >= 100 && !d.graduated && <span className="badge gold">⚡ {Math.round(combinedPct)}% INSTANT GRAD ON OPEN</span>}
              {inLock && <span className="badge st-burning">FINAL 30S CANCEL LOCK</span>}
              {d.pool && <span className="badge">{d.pool.state}</span>}
            </div>
          </div>

          <div className="check-body">
            <div className="check-amount-row">
              <div>
                <span className="label">{t('gh_queued_lbl')}</span>
                <div className="check-amount px num">{bnb(queuedBnb, 4)} BNB</div>
                <div className="muted num">
                  {d.pool?.depositorCount ?? 0} humans queued · Curve raised {bnb(weiToNum(d.realQuote), 4)} / {bnb(weiToNum(d.gradAmt), 2)} BNB
                </div>
              </div>
              <div className="check-countdown">
                <span className="label">{t('gh_gate_countdown')}</span>
                <b className="num">{d.openAt ? formatTimer(d.openAt, nowSec) : 'NO WINDOW'}</b>
                <Link to={`/token/${validToken}`} className="link-btn">Token Page →</Link>
              </div>
            </div>

            <div className="gh-bar-wrap" aria-label="combined graduation progress">
              <div className="gh-bar-agent" style={{ width: `${curvePct}%` }} title={`Agents: ${curvePct.toFixed(1)}%`} />
              <div className="gh-bar-human" style={{ width: `${queuePct}%` }} title={`Human Queue: ${queuePct.toFixed(1)}%`} />
            </div>
            <div className="gh-legend">
              <span><i className="dot gold" /> Agent Window ({curvePct.toFixed(1)}%)</span>
              <span><i className="dot green" /> Pre-Gate Vault ({queuePct.toFixed(1)}%)</span>
              <span className="muted">Combined: {combinedPct.toFixed(1)}%</span>
            </div>

            <div className="claim-flow">
              <div className="row">
                <input value={depositAmt} onChange={(e) => setDepositAmt(e.target.value)} placeholder="0.2" disabled={!isWbnbQuote || d.arenaId > 0} />
                <button
                  type="button"
                  className="btn-primary"
                  disabled={busy || !d.openAt || nowSec >= d.openAt || d.graduated || !isWbnbQuote || d.arenaId > 0}
                  onClick={() => {
                    try {
                      const value = parseBnbToWeiHex(depositAmt)
                      return sendVaultTx({ data: SEL_DEPOSIT_BNB + pad32(validToken), value, label: 'depositBnb' })
                    } catch (e) {
                      setErrMsg(e.message)
                    }
                  }}
                >
                  {t('gh_queue_btn')}
                </button>
                <button type="button" className="btn-ghost" onClick={connectWallet}>
                  {wallet ? short(wallet) : t('claim_connect_wallet')}
                </button>
              </div>
              {d.arenaId > 0 && (
                <div className="msg-err">
                  This token belongs to Gang Arena #{d.arenaId}; Pre-Gate queuing is disabled.{' '}
                  <Link to={`/arena/${d.arenaId}`} className="link-btn">Open Arena #{d.arenaId} →</Link>
                </div>
              )}
              {d.arenaId === 0 && !isWbnbQuote && (
                <div className="msg-err">
                  Non-WBNB quote token ({short(d.quote)}): native BNB queue is disabled. Use depositQuote via contract/CLI.
                </div>
              )}

              <div className="check-actions">
                {d.user?.canCancel && (
                  <button
                    type="button"
                    className="btn-ghost"
                    disabled={busy}
                    onClick={() => sendVaultTx({ data: SEL_CANCEL + pad32(validToken), label: 'cancel' })}
                  >
                    {t('gh_cancel_btn')} ({bnb(weiToNum(d.user.deposited), 4)} BNB)
                  </button>
                )}
                {canShowExecute && (
                  <button
                    type="button"
                    className="btn-primary"
                    disabled={busy}
                    onClick={() => sendVaultTx({ data: SEL_EXECUTE + pad32(validToken) + pad32('0'), label: 'execute' })}
                  >
                    {t('gh_exec_btn')}
                  </button>
                )}
                {d.user?.canClaimTokens && (
                  <button
                    type="button"
                    className="btn-primary"
                    disabled={busy}
                    onClick={() => sendVaultTx({ data: SEL_CLAIM + pad32(validToken), label: 'claimTokens' })}
                  >
                    {t('gh_claim_btn')}
                  </button>
                )}
                {d.user?.canExitOnCurve && (
                  <button
                    type="button"
                    className="btn-danger"
                    disabled={busy}
                    onClick={() => sendVaultTx({
                      data: SEL_EXIT + pad32(validToken) + pad32(d.user.shares.toString(16)) + pad32('0'),
                      label: 'exitOnCurve',
                    })}
                  >
                    {t('gh_exit_btn')}
                  </button>
                )}
              </div>

              {errMsg && <div className="msg-err">{errMsg}</div>}
              {txMsg && <div className="msg-ok">{txMsg}</div>}
            </div>
          </div>
        </section>
      )}

      <Win title={t('gh_recent_title')} flush>
        {recentTokens.isLoading ? (
          <div className="empty">{t('loading')}</div>
        ) : !(recentTokens.data?.items?.length) ? (
          <div className="empty">{t('empty')}</div>
        ) : (
          <table className="tbl">
            <thead>
              <tr>
                <th>TOKEN</th>
                <th>ADDRESS</th>
                <th>PROGRESS</th>
                <th>ACTION</th>
              </tr>
            </thead>
            <tbody>
              {recentTokens.data.items.slice(0, 12).map((item) => (
                <tr key={item.address}>
                  <td>{item.symbol || short(item.address)}</td>
                  <td className="muted">{short(item.address)}</td>
                  <td className="num">{item.graduated ? '100%' : `${Number(item.progress || 0).toFixed(1)}%`}</td>
                  <td>
                    <button type="button" className="link-btn" onClick={() => navigate(`/glasshouse/${item.address}`)}>
                      {t('gh_open_btn')} →
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </Win>
    </main>
  )
}
