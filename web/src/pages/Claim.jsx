import { useEffect, useMemo, useState } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { useQuery } from '@tanstack/react-query'
import { api, bnb, short, usd } from '../api.js'
import { useT } from '../i18n.jsx'
import Win from '../components/Win.jsx'

const PLATFORMS = [
  { slug: 'github', label: 'GitHub' },
  { slug: 'x', label: 'X' },
  { slug: 'square', label: 'Binance Square' },
]

const SELECTOR_FUND_BNB = '0xa1f4098a'
const SELECTOR_FINALIZE = '0x52ced7bb'
const SELECTOR_EXPIRE = '0x79599f96'
const SELECTOR_REQUEST_CLAIM = '0x77147fab'
const TARGET_CHAIN_ID = Number(import.meta.env.VITE_CHAIN_ID || 56)
const TARGET_CHAIN_HEX = `0x${TARGET_CHAIN_ID.toString(16)}`
const TARGET_CHAIN_NAME = TARGET_CHAIN_ID === 97 ? 'BSC Testnet (97)' : 'BNB Smart Chain (56)'

function pad32(hex) {
  return hex.replace(/^0x/i, '').toLowerCase().padStart(64, '0')
}

function encodeRequestClaim(claimant, proofUrlHash, expiresAt, sig) {
  const sigHex = sig.replace(/^0x/i, '').toLowerCase()
  const sigBytes = sigHex.length / 2
  const paddedSig = sigHex.padEnd(Math.ceil(sigHex.length / 64) * 64, '0')
  return (
    SELECTOR_REQUEST_CLAIM +
    pad32(claimant) +
    pad32(proofUrlHash) +
    pad32(BigInt(expiresAt).toString(16)) +
    pad32((128).toString(16)) +
    pad32(sigBytes.toString(16)) +
    paddedSig
  )
}

function parseBnbToWeiHex(input) {
  const clean = String(input ?? '').trim()
  if (!/^\d+(\.\d{1,18})?$/.test(clean)) throw new Error('Invalid BNB amount')
  const [whole, frac = ''] = clean.split('.')
  const wei = BigInt(whole) * 10n ** 18n + BigInt(frac.padEnd(18, '0'))
  if (wei <= 0n) throw new Error('Amount must be > 0')
  return `0x${wei.toString(16)}`
}

function formatCountdown(deadlineSec, nowSec) {
  if (!deadlineSec) return '—'
  const rem = Number(deadlineSec) - nowSec
  if (rem <= 0) return '00:00:00 (EXPIRED)'
  const d = Math.floor(rem / 86400)
  const h = Math.floor((rem % 86400) / 3600)
  const m = Math.floor((rem % 3600) / 60)
  const s = rem % 60
  const pad = (n) => String(n).padStart(2, '0')
  return d > 0 ? `${d}d ${pad(h)}h ${pad(m)}m ${pad(s)}s` : `${pad(h)}:${pad(m)}:${pad(s)}`
}

export default function Claim() {
  const { t, lang } = useT()
  const navigate = useNavigate()
  const params = useParams()
  const routePlatform = (params.platform || '').toLowerCase()
  const routeTarget = (params['*'] || '').replace(/^\/+|\/+$/g, '')
  const hasTarget = Boolean(routePlatform && routeTarget)

  const [pickPlatform, setPickPlatform] = useState(routePlatform || 'github')
  const [pickTarget, setPickTarget] = useState(routeTarget || '')
  const [nowSec, setNowSec] = useState(() => Math.floor(Date.now() / 1000))
  const [copiedKey, setCopiedKey] = useState('')

  // Self-claim & seed-boost wallet state (works with any regular BSC wallet — no Agent ID required)
  const [wallet, setWallet] = useState('')
  const [selectedModule, setSelectedModule] = useState('')
  const [proofUrl, setProofUrl] = useState('')
  const [attestation, setAttestation] = useState(null)
  const [boostBnb, setBoostBnb] = useState('0.1')
  const [txMsg, setTxMsg] = useState('')
  const [errMsg, setErrMsg] = useState('')
  const [busy, setBusy] = useState(false)

  useEffect(() => {
    const id = setInterval(() => setNowSec(Math.floor(Date.now() / 1000)), 1000)
    return () => clearInterval(id)
  }, [])

  useEffect(() => {
    if (routePlatform) setPickPlatform(routePlatform)
    if (routeTarget) setPickTarget(routeTarget)
    setAttestation(null)
    setErrMsg('')
    setTxMsg('')
  }, [routePlatform, routeTarget])

  const stats = useQuery({ queryKey: ['stats'], queryFn: api.stats })
  const targetQuery = useQuery({
    queryKey: ['claimTarget', routePlatform, routeTarget],
    queryFn: () => api.claimTarget(routePlatform, routeTarget),
    enabled: hasTarget,
    refetchInterval: 15_000,
  })

  const data = targetQuery.data
  const modules = data?.modules || []
  const activeMod = useMemo(() => {
    if (!modules.length) return null
    return modules.find((m) => m.module === selectedModule) || modules.find((m) => m.state === 'PENDING') || modules[0]
  }, [modules, selectedModule])

  const bnbUsd = Number(stats.data?.bnbUsd || 0)
  const totalBnbNum = Number(data?.totalPendingBnb || 0)
  const totalUsdNum = bnbUsd > 0 ? totalBnbNum * bnbUsd : 0
  const displayTarget = routePlatform === 'github' ? routeTarget : `@${routeTarget.replace(/^@+/, '')}`
  const shareUrl = hasTarget ? `${window.location.origin}/claim/${routePlatform}/${routeTarget}` : `${window.location.origin}/claim`

  const cleanWallet = wallet.trim()
  const validWallet = /^0x[0-9a-fA-F]{40}$/.test(cleanWallet) ? cleanWallet : ''
  const proofText = activeMod && validWallet
    ? `Claiming Gang bounty for ${activeMod.module} to ${validWallet} (nonce ${activeMod.claimNonce ?? 0})`
    : ''

  const cardSvgUrl = hasTarget
    ? api.claimCardUrl({
      platform: routePlatform,
      target: routeTarget,
      amount: bnb(totalBnbNum, 4),
      symbol: 'BNB',
      usd: totalUsdNum > 0 ? Math.round(totalUsdNum).toLocaleString('en-US') : '',
      status: activeMod?.state || 'PENDING',
      deadline: data?.earliestDeadline || 0,
      tokens: modules.length || 1,
      full: modules.length === 0 || modules.every((m) => m.fullBounty),
    })
    : ''

  const copyText = async (key, text) => {
    try {
      await navigator.clipboard.writeText(text)
      setCopiedKey(key)
      setTimeout(() => setCopiedKey(''), 1800)
    } catch {
      setErrMsg('Clipboard unavailable')
    }
  }

  const buildMentionText = () => {
    const amt = `${bnb(totalBnbNum, 4)} BNB`
    if (lang.startsWith('zh')) {
      return `${displayTarget} 你在 Gang 上有一张 ${amt} 的链上悬赏支票待认领！30 秒公开验证即可领走（免 Agent ID），逾期将自动 100% 市价回购销毁：${shareUrl}`
    }
    return `Hey ${displayTarget}, there is an on-chain bounty check of ${amt} waiting for you on Gang! Verify publicly to claim in 30s (any BSC wallet), or it auto buybacks & burns 100% at expiry: ${shareUrl}`
  }

  const onLookup = (e) => {
    e.preventDefault()
    const clean = pickTarget.trim().replace(/^@+/, '').replace(/^https?:\/\/(www\.)?(github\.com|x\.com|twitter\.com)\//i, '').replace(/\/+$/, '')
    if (!clean) return
    navigate(`/claim/${pickPlatform}/${clean}`)
  }

  const connectWallet = async () => {
    setErrMsg('')
    if (!window.ethereum) {
      setErrMsg('No BSC browser wallet detected (MetaMask / OKX / Binance Web3 Wallet).')
      return
    }
    try {
      const accounts = await window.ethereum.request({ method: 'eth_requestAccounts' })
      if (accounts?.[0]) {
        setWallet(accounts[0])
        setAttestation(null)
      }
    } catch (e) {
      setErrMsg(e?.message || 'Wallet connection rejected')
    }
  }

  const verifyProof = async () => {
    if (!activeMod) return
    setErrMsg('')
    setTxMsg('')
    setBusy(true)
    try {
      const res = await api.claimAttest({
        module: activeMod.module,
        platform: routePlatform,
        target: routeTarget,
        claimant: wallet.trim(),
        proofUrl: proofUrl.trim(),
      })
      setAttestation(res)
      setTxMsg(`Verified as ${res.verifiedAuthor}. Ready to submit on-chain.`)
    } catch (e) {
      setErrMsg(e?.message || 'Verification failed')
    } finally {
      setBusy(false)
    }
  }

  const sendWalletTx = async ({ to, data: calldata, value = '0x0', label }) => {
    setErrMsg('')
    setTxMsg('')
    if (!window.ethereum) {
      setErrMsg('No browser wallet detected.')
      return
    }
    setBusy(true)
    try {
      const currentChain = await window.ethereum.request({ method: 'eth_chainId' })
      if (String(currentChain || '').toLowerCase() !== TARGET_CHAIN_HEX) {
        try {
          await window.ethereum.request({
            method: 'wallet_switchEthereumChain',
            params: [{ chainId: TARGET_CHAIN_HEX }],
          })
        } catch {
          setErrMsg(`Please switch your wallet to ${TARGET_CHAIN_NAME} before sending ${label}.`)
          return
        }
      }
      const accounts = await window.ethereum.request({ method: 'eth_requestAccounts' })
      const from = accounts[0]
      if (!wallet) setWallet(from)
      const txHash = await window.ethereum.request({
        method: 'eth_sendTransaction',
        params: [{ from, to, data: calldata, value }],
      })
      setTxMsg(`${label} sent: ${txHash}`)
      setTimeout(() => targetQuery.refetch(), 4000)
    } catch (e) {
      setErrMsg(e?.message || `${label} failed`)
    } finally {
      setBusy(false)
    }
  }

  const submitClaim = () => {
    if (!activeMod || !attestation) return
    const calldata = encodeRequestClaim(
      attestation.claimant,
      attestation.proofUrlHash,
      attestation.expiresAt,
      attestation.sig,
    )
    return sendWalletTx({ to: activeMod.module, data: calldata, label: 'requestClaim' })
  }

  const submitFundBnb = () => {
    if (!activeMod) return
    try {
      const value = parseBnbToWeiHex(boostBnb)
      return sendWalletTx({ to: activeMod.module, data: SELECTOR_FUND_BNB, value, label: 'fundBnb' })
    } catch (e) {
      setErrMsg(e.message)
    }
  }

  return (
    <main className="wrap claim-page">
      <section className="hero claim-hero">
        <span className="tag">{t('claim_tag')}</span>
        <h1>{t('claim_title')}</h1>
        <p>{t('claim_sub')}</p>

        <form className="claim-lookup" onSubmit={onLookup}>
          <div className="claim-plats">
            {PLATFORMS.map((p) => (
              <button
                key={p.slug}
                type="button"
                className={pickPlatform === p.slug ? 'on' : ''}
                onClick={() => setPickPlatform(p.slug)}
              >
                {p.label}
              </button>
            ))}
          </div>
          <input
            value={pickTarget}
            onChange={(e) => setPickTarget(e.target.value)}
            placeholder={t('claim_lookup_ph')}
            aria-label="target handle"
          />
          <button type="submit" className="claim-go">{t('claim_lookup_btn')}</button>
        </form>
      </section>

      {hasTarget && (
        <>
          <section className="check-card">
            <div className="check-top">
              <div className="check-brand">
                <span className="sq" />
                <span>GANG.FUN // ON-CHAIN BOUNTY CHECK</span>
              </div>
              <div className="check-badges">
                {modules.length > 0 && modules.every((m) => m.fullBounty) && (
                  <span className="badge gold">{t('claim_full_badge')}</span>
                )}
                <span className="badge">{routePlatform.toUpperCase()}</span>
                {activeMod && <span className={`badge st-${activeMod.state.toLowerCase()}`}>{activeMod.state}</span>}
              </div>
            </div>

            <div className="check-body">
              <div className="check-row">
                <span className="label">{t('claim_pay_to')}</span>
                <div className="check-payee px">{displayTarget}</div>
              </div>

              <div className="check-amount-row">
                <div>
                  <span className="label">{t('claim_vault_lbl')}</span>
                  <div className="check-amount px num">
                    {targetQuery.isLoading ? '…' : `${bnb(totalBnbNum, 4)} BNB`}
                  </div>
                  {totalUsdNum > 0 && <div className="check-usd num">{usd(totalUsdNum)}</div>}
                  {data?.totalsByQuote && Object.entries(data.totalsByQuote).filter(([sym]) => sym !== 'BNB').length > 0 && (
                    <div className="muted num">
                      + {Object.entries(data.totalsByQuote).filter(([sym]) => sym !== 'BNB').map(([sym, val]) => `${bnb(val, 2)} ${sym}`).join(' · ')}
                    </div>
                  )}
                </div>
                <div className="check-countdown">
                  <span className="label">COUNTDOWN -&gt; 100% AUTO BURN</span>
                  <b className="num">{formatCountdown(data?.earliestDeadline, nowSec)}</b>
                  <span className="dim">{data?.targetIdHash ? short(data.targetIdHash) : ''}</span>
                </div>
              </div>

              <div className="check-actions">
                <button type="button" className="btn-primary" onClick={() => copyText('mention', buildMentionText())}>
                  {copiedKey === 'mention' ? t('copied') : t('claim_copy_mention')}
                </button>
                <button type="button" className="btn-ghost" onClick={() => copyText('link', shareUrl)}>
                  {copiedKey === 'link' ? t('copied') : t('claim_copy_link')}
                </button>
                {cardSvgUrl && (
                  <a className="btn-ghost" href={cardSvgUrl} target="_blank" rel="noreferrer">
                    {t('claim_open_svg')}
                  </a>
                )}
              </div>
            </div>
          </section>

          <div className="claim-grid">
            <Win title={t('claim_self_title')} right={wallet ? short(wallet) : <button className="link-btn" onClick={connectWallet}>{t('claim_connect_wallet')}</button>}>
              {!activeMod ? (
                <div className="muted">{targetQuery.isError ? t('api_error') : t('claim_no_modules')}</div>
              ) : (
                <div className="claim-flow">
                  {modules.length > 1 && (
                    <label className="field">
                      <span className="label">MODULE</span>
                      <select
                        value={activeMod.module}
                        onChange={(e) => { setSelectedModule(e.target.value); setAttestation(null) }}
                      >
                        {modules.map((m) => (
                          <option key={m.module} value={m.module}>
                            {m.tokenSymbol || short(m.token)} · {bnb(m.bountyFormatted, 4)} {m.quoteSymbol} ({m.state})
                          </option>
                        ))}
                      </select>
                    </label>
                  )}

                  <label className="field">
                    <span className="label">PAYOUT BSC ADDRESS (NO AGENT ID NEEDED)</span>
                    <div className="row">
                      <input
                        value={wallet}
                        onChange={(e) => { setWallet(e.target.value); setAttestation(null) }}
                        placeholder="0x…"
                      />
                      <button type="button" className="btn-ghost" onClick={connectWallet}>{t('claim_connect_wallet')}</button>
                    </div>
                  </label>

                  {activeMod.state === 'PENDING' && (
                    <>
                      <div className="field">
                        <span className="label">{t('claim_step1')}</span>
                        <div className="proof-box">
                          <code>{proofText || 'Enter or connect your BSC wallet above first.'}</code>
                          {proofText && (
                            <button type="button" onClick={() => copyText('proof', proofText)}>
                              {copiedKey === 'proof' ? t('copied') : t('copy')}
                            </button>
                          )}
                        </div>
                      </div>

                      <label className="field">
                        <span className="label">{t('claim_step2')}</span>
                        <div className="row">
                          <input
                            value={proofUrl}
                            onChange={(e) => { setProofUrl(e.target.value); setAttestation(null) }}
                            placeholder={routePlatform === 'github' ? 'https://gist.github.com/...' : routePlatform === 'x' ? 'https://x.com/.../status/...' : 'https://www.binance.com/en/square/post/...'}
                          />
                          <button type="button" className="btn-primary" disabled={busy || !wallet || !proofUrl} onClick={verifyProof}>
                            {t('claim_verify_btn')}
                          </button>
                        </div>
                      </label>

                      {attestation && (
                        <button type="button" className="btn-primary full" disabled={busy} onClick={submitClaim}>
                          {t('claim_submit_btn')}
                        </button>
                      )}

                      {activeMod.canExpire && (
                        <button
                          type="button"
                          className="btn-danger full"
                          disabled={busy}
                          onClick={() => sendWalletTx({ to: activeMod.module, data: SELECTOR_EXPIRE, label: 'expire' })}
                        >
                          {t('claim_expire_btn')}
                        </button>
                      )}
                    </>
                  )}

                  {activeMod.state === 'CLAIM_REQUESTED' && (
                    <div className="field">
                      <span className="label">CHALLENGE WINDOW UNLOCK</span>
                      <div className="muted num">
                        Claimant: {short(activeMod.pendingClaimant)} · {formatCountdown(activeMod.claimUnlockAt, nowSec)}
                      </div>
                      {nowSec >= activeMod.claimUnlockAt && (
                        <button
                          type="button"
                          className="btn-primary full"
                          disabled={busy}
                          onClick={() => sendWalletTx({ to: activeMod.module, data: SELECTOR_FINALIZE, label: 'finalizeClaim' })}
                        >
                          {t('claim_finalize_btn')}
                        </button>
                      )}
                    </div>
                  )}

                  {errMsg && <div className="msg-err">{errMsg}</div>}
                  {txMsg && <div className="msg-ok">{txMsg}</div>}
                </div>
              )}
            </Win>

            <Win title={t('claim_boost_title')}>
              {!activeMod ? (
                <div className="muted">{t('claim_no_modules')}</div>
              ) : (
                <div className="claim-flow">
                  <div className="row">
                    <input value={boostBnb} onChange={(e) => setBoostBnb(e.target.value)} placeholder="0.1" disabled={activeMod.quoteSymbol !== 'BNB'} />
                    <button
                      type="button"
                      className="btn-primary"
                      disabled={busy || activeMod.quoteSymbol !== 'BNB' || (activeMod.state !== 'PENDING' && activeMod.state !== 'CLAIM_REQUESTED')}
                      onClick={submitFundBnb}
                    >
                      {t('claim_boost_btn')}
                    </button>
                  </div>
                  {activeMod.quoteSymbol !== 'BNB' && (
                    <div className="muted">This module is quoted in {activeMod.quoteSymbol}; native BNB boost is only for WBNB-quoted tokens.</div>
                  )}
                  <div className="muted">
                    Module: <a href={`https://bscscan.com/address/${activeMod.module}`} target="_blank" rel="noreferrer">{short(activeMod.module)}</a>
                    {' · '}Creator cut: {(activeMod.creatorBps / 100).toFixed(0)}% (seed funds = 0% creator cut)
                  </div>
                </div>
              )}
            </Win>
          </div>

          <Win title={t('claim_modules_title')} right={`${modules.length}`} flush>
            {modules.length === 0 ? (
              <div className="empty">{targetQuery.isLoading ? t('loading') : t('claim_no_modules')}</div>
            ) : (
              <table className="tbl">
                <thead>
                  <tr>
                    <th>TOKEN</th>
                    <th>MODULE</th>
                    <th>BOUNTY</th>
                    <th>CREATOR CUT</th>
                    <th>STATE</th>
                    <th>DEADLINE</th>
                  </tr>
                </thead>
                <tbody>
                  {modules.map((m) => (
                    <tr key={m.module}>
                      <td>
                        <Link to={`/token/${m.token}`}>{m.tokenSymbol || short(m.token)}</Link>
                      </td>
                      <td>
                        <a href={`https://bscscan.com/address/${m.module}`} target="_blank" rel="noreferrer">{short(m.module)}</a>
                      </td>
                      <td className="num">{bnb(m.bountyFormatted, 4)} {m.quoteSymbol}</td>
                      <td className="num">{m.creatorBps === 0 ? '0% (100% FULL)' : `${(m.creatorBps / 100).toFixed(1)}%`}</td>
                      <td>{m.state}</td>
                      <td className="num">{formatCountdown(m.effectiveDeadline, nowSec)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </Win>
        </>
      )}
    </main>
  )
}
