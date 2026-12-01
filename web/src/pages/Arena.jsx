import { useCallback, useEffect, useState } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { useQuery } from '@tanstack/react-query'
import { api, bnb, short } from '../api.js'
import { useT } from '../i18n.jsx'
import Win from '../components/Win.jsx'

const PAD3 = import.meta.env.VITE_PAD3 || '0x2bEbED4be8c8F46C17776C71D7a6A45dbC5CAB29'
const RPC_URL = import.meta.env.VITE_BSC_RPC || 'https://bsc-dataseed.binance.org'
const TARGET_CHAIN_ID = Number(import.meta.env.VITE_CHAIN_ID || 56)
const TARGET_CHAIN_HEX = `0x${TARGET_CHAIN_ID.toString(16)}`
const TARGET_CHAIN_NAME = TARGET_CHAIN_ID === 97 ? 'BSC Testnet (97)' : 'BNB Smart Chain (56)'

const SEL_WBNB = '0x8d72647e'
const SEL_OWNER = '0x8da5cb5b'
const SEL_ARENA_COUNT = '0x74b06938'
const SEL_GET_ARENA = '0x6da9bc5a'
const SEL_GET_SIDES = '0x67262ea6'
const SEL_CAN_SETTLE = '0x4e6e8cf9'
const SEL_SCHEDULE_END = '0xe7ed810d'
const SEL_SETTLE = '0x231b510e'
const SEL_CLAIM_REFUND = '0x0dd65f84'
const SEL_PREVIEW_REFUND = '0x3e3552dc'
const SEL_APPROVE = '0x095ea7b3'
const SEL_ALLOWANCE = '0xdd62ed3e'
const SEL_SYMBOL = '0x95d89b41'
const SEL_DECIMALS = '0x313ce567'

const ARENA_STATES = ['NONE', 'ACTIVE', 'SETTLED']
const SIDE_COLORS = ['red', 'blue', 'gold', 'green']

function padUint(n) {
  return BigInt(n).toString(16).padStart(64, '0')
}

function padAddr(hex) {
  return hex.replace(/^0x/i, '').toLowerCase().padStart(64, '0')
}

function wordBigInt(hex, index) {
  const clean = String(hex || '').replace(/^0x/i, '')
  const slice = clean.slice(index * 64, (index + 1) * 64)
  return slice ? BigInt(`0x${slice}`) : 0n
}

function wordAddr(hex, index) {
  const clean = String(hex || '').replace(/^0x/i, '')
  const slice = clean.slice(index * 64 + 24, (index + 1) * 64)
  return slice ? `0x${slice}` : '0x0000000000000000000000000000000000000000'
}

function decodeAbiString(hex) {
  const clean = String(hex || '').replace(/^0x/i, '')
  if (clean.length < 128) return ''
  const len = Number(BigInt(`0x${clean.slice(64, 128)}`))
  if (!len || len > 64) return ''
  const bytesHex = clean.slice(128, 128 + len * 2)
  let out = ''
  for (let i = 0; i < bytesHex.length; i += 2) {
    out += String.fromCharCode(parseInt(bytesHex.slice(i, i + 2), 16))
  }
  return out.replace(/[^\x20-\x7e]/g, '')
}

function unitsToNum(w, decimals = 18) {
  return Number(w) / (10 ** decimals)
}

function isZeroAddr(a) {
  return !a || /^0x0{40}$/i.test(a)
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

function formatCountdown(endAt, nowSec) {
  if (!endAt) return 'RACE TO GRAD · NO TIMER'
  const rem = endAt - nowSec
  if (rem <= 0) return 'TIME UP'
  const d = Math.floor(rem / 86400)
  const h = Math.floor((rem % 86400) / 3600)
  const m = Math.floor((rem % 3600) / 60)
  const s = rem % 60
  if (d > 0) return `${d}d ${String(h).padStart(2, '0')}h ${String(m).padStart(2, '0')}m`
  return h > 0
    ? `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`
    : `${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}`
}

export default function Arena() {
  const { t } = useT()
  const navigate = useNavigate()
  const { id: routeId, slug: routeSlug } = useParams()
  const [idInput, setIdInput] = useState(routeId || '')
  const [nowSec, setNowSec] = useState(() => Math.floor(Date.now() / 1000))
  const [wallet, setWallet] = useState('')
  const [busy, setBusy] = useState(false)
  const [txMsg, setTxMsg] = useState('')
  const [errMsg, setErrMsg] = useState('')

  useEffect(() => {
    const timer = setInterval(() => setNowSec(Math.floor(Date.now() / 1000)), 1000)
    return () => clearInterval(timer)
  }, [])

  useEffect(() => {
    if (routeId) setIdInput(routeId)
    setTxMsg('')
    setErrMsg('')
  }, [routeId, routeSlug])

  const campaignsQuery = useQuery({
    queryKey: ['arena', 'campaigns'],
    queryFn: async () => {
      try {
        const res = await api.arenaCampaigns()
        return res?.items || []
      } catch {
        return []
      }
    },
    refetchInterval: 20_000,
  })
  const campaigns = campaignsQuery.data || []
  const activeCampaign = routeSlug
    ? campaigns.find((c) => c.slug === routeSlug) || null
    : (!routeId
      ? (campaigns.find((c) => c.status === 'LIVE' && c.arenaId) || campaigns.find((c) => c.arenaId) || null)
      : campaigns.find((c) => String(c.arenaId) === String(routeId)) || null)

  const countQuery = useQuery({
    queryKey: ['arena', 'count'],
    queryFn: async () => {
      try {
        const hex = await ethCall(PAD3, SEL_ARENA_COUNT)
        return Number(wordBigInt(hex, 0))
      } catch {
        return 0
      }
    },
    refetchInterval: 15_000,
  })

  const activeId = routeId && /^\d+$/.test(routeId)
    ? Number(routeId)
    : routeSlug
      ? (activeCampaign?.arenaId || 0)
      : (activeCampaign?.arenaId || countQuery.data || 0)

  const fetchArena = useCallback(async () => {
    if (!activeId || activeId <= 0) return null
    const idArg = padUint(activeId)
    const [aHex, sHex, settleHex, wbnbHex, ownerHex] = await Promise.all([
      ethCall(PAD3, SEL_GET_ARENA + idArg),
      ethCall(PAD3, SEL_GET_SIDES + idArg),
      ethCall(PAD3, SEL_CAN_SETTLE + idArg),
      ethCall(PAD3, SEL_WBNB).catch(() => '0x'),
      ethCall(PAD3, SEL_OWNER).catch(() => '0x'),
    ])
    const id = Number(wordBigInt(aHex, 0))
    if (id === 0) return null
    const quote = wordAddr(aHex, 14)
    const padWbnb = wordAddr(wbnbHex, 0).toLowerCase()
    const padOwner = wordAddr(ownerHex, 0)
    const isWbnb = !isZeroAddr(padWbnb) && quote.toLowerCase() === padWbnb
    let quoteSymbol = 'BNB'
    let quoteDecimals = 18
    if (!isWbnb && !isZeroAddr(quote)) {
      const [symHex, decHex] = await Promise.all([
        ethCall(quote, SEL_SYMBOL).catch(() => '0x'),
        ethCall(quote, SEL_DECIMALS).catch(() => '0x'),
      ])
      const sym = decodeAbiString(symHex)
      if (sym) quoteSymbol = sym
      const dec = Number(wordBigInt(decHex, 0))
      if (dec > 0 && dec <= 36) quoteDecimals = dec
    }
    const arena = {
      id,
      state: ARENA_STATES[Number(wordBigInt(aHex, 1))] || 'NONE',
      sideCount: Number(wordBigInt(aHex, 2)),
      overtimeUsed: Number(wordBigInt(aHex, 3)),
      maxOvertimes: Number(wordBigInt(aHex, 4)),
      koTriggered: wordBigInt(aHex, 5) !== 0n,
      deserterFeeBps: Number(wordBigInt(aHex, 6)),
      lootBps: Number(wordBigInt(aHex, 7)),
      refundBps: Number(wordBigInt(aHex, 8)),
      startAt: Number(wordBigInt(aHex, 9)),
      endAt: Number(wordBigInt(aHex, 10)),
      overtimeWindow: Number(wordBigInt(aHex, 11)),
      overtimeStep: Number(wordBigInt(aHex, 12)),
      creator: wordAddr(aHex, 13),
      padOwner,
      quote,
      quoteSymbol,
      quoteDecimals,
      winner: wordAddr(aHex, 15),
      leader: wordAddr(aHex, 16),
      leaderReachedAt: Number(wordBigInt(aHex, 17)),
      canSettle: wordBigInt(settleHex, 0) !== 0n,
    }
    const count = Number(wordBigInt(sHex, 1))
    const rawSides = []
    for (let i = 0; i < count; i++) {
      const base = 2 + i * 11
      rawSides.push({
        token: wordAddr(sHex, base),
        captain: wordAddr(sHex, base + 1),
        overflowModule: wordAddr(sHex, base + 2),
        realQuote: wordBigInt(sHex, base + 3),
        bonusPool: wordBigInt(sHex, base + 4),
        score: wordBigInt(sHex, base + 5),
        gradAmt: wordBigInt(sHex, base + 6),
        graduated: wordBigInt(sHex, base + 7) !== 0n,
        loserRefundPool: wordBigInt(sHex, base + 8),
        loserRefundRemaining: wordBigInt(sHex, base + 9),
        loserSupplySnapshot: wordBigInt(sHex, base + 10),
      })
    }

    const sides = await Promise.all(rawSides.map(async (s, idx) => {
      let symbol = `SIDE-${idx + 1}`
      try {
        const symHex = await ethCall(s.token, SEL_SYMBOL)
        const decoded = decodeAbiString(symHex)
        if (decoded) symbol = decoded
      } catch {}
      let userBal = 0n
      let userRefund = 0n
      let userAllowance = 0n
      if (wallet && /^0x[0-9a-fA-F]{40}$/.test(wallet) && arena.state === 'SETTLED' && s.token.toLowerCase() !== arena.winner.toLowerCase()) {
        try {
          const [rHex, aAllowHex] = await Promise.all([
            ethCall(PAD3, SEL_PREVIEW_REFUND + padAddr(s.token) + padAddr(wallet)),
            ethCall(s.token, SEL_ALLOWANCE + padAddr(wallet) + padAddr(PAD3)),
          ])
          userBal = wordBigInt(rHex, 0)
          userRefund = wordBigInt(rHex, 1)
          userAllowance = wordBigInt(aAllowHex, 0)
        } catch {}
      }
      return { ...s, symbol, userBal, userRefund, userAllowance }
    }))

    return { arena, sides }
  }, [activeId, wallet])

  const arenaQuery = useQuery({
    queryKey: ['arena', 'detail', activeId, wallet],
    queryFn: fetchArena,
    enabled: activeId > 0,
    refetchInterval: 6_000,
  })

  const d = arenaQuery.data
  const matchedCampaign = d && activeCampaign && String(activeCampaign.arenaId) === String(d.arena.id) ? activeCampaign : null
  const qDec = d?.arena?.quoteDecimals ?? 18
  const qSym = d?.arena?.quoteSymbol || 'BNB'
  const totalScore = d ? d.sides.reduce((acc, s) => acc + unitsToNum(s.score, qDec), 0) : 0
  const sortedByScore = d ? [...d.sides].sort((a, b) => (b.score > a.score ? 1 : b.score < a.score ? -1 : 0)) : []
  const leaderSide = sortedByScore[0] || null
  const runnerUp = sortedByScore[1] || null
  const gapRaw = leaderSide && runnerUp && leaderSide.score > runnerUp.score ? leaderSide.score - runnerUp.score : 0n
  const gapNum = unitsToNum(gapRaw, qDec)
  const potentialLootNum = leaderSide && d ? unitsToNum(leaderSide.score, qDec) * (d.arena.lootBps / 10_000) : 0
  const inOvertime = Boolean(d?.arena?.state === 'ACTIVE' && d.arena.overtimeUsed > 0)
  const canSettleNow = Boolean(
    d?.arena?.canSettle
      || (d?.arena?.state === 'ACTIVE' && (d.arena.koTriggered || (d.arena.endAt > 0 && nowSec >= d.arena.endAt))),
  )
  const isOpenEnded = Boolean(d?.arena?.state === 'ACTIVE' && d.arena.endAt === 0 && !d.arena.koTriggered)
  const walletLower = wallet ? wallet.toLowerCase() : ''
  const isArenaOps = Boolean(
    walletLower
      && ((d?.arena?.creator && walletLower === d.arena.creator.toLowerCase())
        || (d?.arena?.padOwner && !isZeroAddr(d.arena.padOwner) && walletLower === d.arena.padOwner.toLowerCase())),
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

  const sendTx = async ({ to, data, label }) => {
    setErrMsg('')
    setTxMsg('')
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
        params: [{ from, to, data, value: '0x0' }],
      })
      setTxMsg(`${label} sent: ${txHash}`)
      setTimeout(() => arenaQuery.refetch(), 4000)
    } catch (e) {
      setErrMsg(e?.message || `${label} failed`)
    } finally {
      setBusy(false)
    }
  }

  const onLookup = (e) => {
    e.preventDefault()
    const clean = idInput.trim()
    if (/^\d+$/.test(clean) && Number(clean) > 0) navigate(`/arena/${clean}`)
  }

  const recentIds = Array.from({ length: Math.min(8, countQuery.data || 0) }, (_, i) => (countQuery.data || 0) - i)

  return (
    <main className="wrap claim-page">
      <section className="hero claim-hero">
        <span className="tag">{t('ar_tag')}</span>
        <h1>{t('ar_title')}</h1>
        <p>{t('ar_sub')}</p>

        <form className="claim-lookup" onSubmit={onLookup}>
          <input
            value={idInput}
            onChange={(e) => setIdInput(e.target.value)}
            placeholder={t('ar_input_ph')}
            aria-label="arena id"
          />
          <button type="submit" className="claim-go">{t('ar_open_btn')}</button>
          <button type="button" className="btn-ghost" onClick={connectWallet}>
            {wallet ? short(wallet) : t('claim_connect_wallet')}
          </button>
          <Link to="/arena/admin" className="btn-ghost">Ops Config →</Link>
        </form>
      </section>

      {campaigns.length > 0 && (
        <Win title="GANG WAR · ARENA CAMPAIGNS" right={<Link to="/arena/admin" className="link-btn">Ops Config →</Link>}>
          <div className="arena-sides-grid">
            {campaigns.map((c) => (
              <div key={c.slug} className={`arena-side ${c.featured ? 'winner' : ''}`}>
                {c.bannerUrl && (
                  <img
                    src={c.bannerUrl}
                    alt={c.title}
                    loading="lazy"
                    style={{ width: '100%', maxHeight: 110, objectFit: 'cover', borderRadius: 4, marginBottom: 8 }}
                  />
                )}
                <div className="arena-side-head">
                  <b>{c.title}</b>
                  <div className="check-badges">
                    {c.featured && <span className="badge gold">FEATURED</span>}
                    <span className={`badge ${c.status === 'LIVE' ? 'st-claimed' : ''}`}>{c.status}</span>
                    {c.badge && <span className="badge">{c.badge}</span>}
                  </div>
                </div>
                {c.subtitle && <div className="muted">{c.subtitle}</div>}
                {c.bonusNote && <div className="check-usd">{c.bonusNote}</div>}
                <div className="check-actions">
                  <button
                    type="button"
                    className={activeCampaign?.slug === c.slug ? 'btn-primary' : 'btn-ghost'}
                    onClick={() => navigate(c.arenaId ? `/arena/${c.arenaId}` : `/arena/c/${c.slug}`)}
                  >
                    {c.arenaId ? `Enter Arena #${c.arenaId} →` : 'View Campaign →'}
                  </button>
                </div>
              </div>
            ))}
          </div>
        </Win>
      )}

      {d ? (
        <section className={`check-card ${inOvertime ? 'arena-overtime' : ''}`}>
          <div className="check-top">
            <div className="check-brand">
              <span className="sq" />
              <span>
                {matchedCampaign ? `${matchedCampaign.title.toUpperCase()} // ` : ''}
                GANG ARENA #{d.arena.id} // {d.arena.sideCount}-WAY BATTLE ROYALE
              </span>
            </div>
            <div className="check-badges">
              {isOpenEnded && <span className="badge gold">OPEN-ENDED CAMPAIGN</span>}
              {d.arena.koTriggered && <span className="badge gold">⚡ EARLY KO</span>}
              {inOvertime && <span className="badge st-burning">🔥 OVERTIME {d.arena.overtimeUsed}/{d.arena.maxOvertimes}</span>}
              <span className="badge">{d.arena.state}</span>
              <span className="badge">LOOT {d.arena.lootBps / 100}% · REFUND {d.arena.refundBps / 100}% · DESERTER {d.arena.deserterFeeBps / 100}%</span>
            </div>
          </div>

          <div className="check-body">
            {matchedCampaign?.rules && <div className="muted">{matchedCampaign.rules}</div>}
            <div className="check-amount-row">
              <div>
                <span className="label">{t('ar_pot_lbl')}</span>
                <div className="check-amount px num">{bnb(totalScore, 4)} {qSym}</div>
                {d.arena.state === 'ACTIVE' && leaderSide && runnerUp && leaderSide.score > 0n && (
                  <div className="muted num">
                    {gapRaw === 0n ? (
                      <>DEAD HEAT! Next buy takes the lead to claim <b>{bnb(potentialLootNum, 4)} {qSym}</b> loot!</>
                    ) : (
                      <>{runnerUp.symbol} trails {leaderSide.symbol} by <b>{bnb(gapNum, 4)} {qSym}</b> — flip the lead to devour <b>{bnb(potentialLootNum, 4)} {qSym}</b> loot!</>
                    )}
                  </div>
                )}
                {d.arena.state === 'SETTLED' && (
                  <div className="muted num">
                    Winner: {isZeroAddr(d.arena.winner) ? 'NO WINNER (0 VOLUME)' : short(d.arena.winner)}
                  </div>
                )}
              </div>
              <div className="check-countdown">
                <span className="label">{d.arena.state === 'SETTLED' ? 'STATUS' : isOpenEnded ? 'MODE' : t('ar_countdown')}</span>
                <b className="num">
                  {d.arena.state === 'SETTLED'
                    ? 'SETTLED'
                    : d.arena.koTriggered
                      ? 'KO · SETTLE NOW'
                      : formatCountdown(d.arena.endAt, nowSec)}
                </b>
                {isOpenEnded && isArenaOps && (
                  <div className="check-actions">
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled={busy}
                      onClick={() => sendTx({
                        to: PAD3,
                        data: SEL_SCHEDULE_END + padUint(d.arena.id) + padUint(300),
                        label: 'scheduleArenaEnd (5m sprint)',
                      })}
                    >
                      Start 5m Final Sprint
                    </button>
                    <button
                      type="button"
                      className="btn-danger"
                      disabled={busy}
                      onClick={() => sendTx({
                        to: PAD3,
                        data: SEL_SCHEDULE_END + padUint(d.arena.id) + padUint(0),
                        label: 'scheduleArenaEnd (close now)',
                      })}
                    >
                      Close Now
                    </button>
                  </div>
                )}
                {canSettleNow && (
                  <button
                    type="button"
                    className="btn-primary"
                    disabled={busy}
                    onClick={() => sendTx({ to: PAD3, data: SEL_SETTLE + padUint(d.arena.id), label: 'settleArena' })}
                  >
                    {t('ar_settle_btn')}
                  </button>
                )}
              </div>
            </div>

            <div className="arena-clash-bar" aria-label="arena clash progress">
              {d.sides.map((s, idx) => {
                const pct = totalScore > 0 ? (unitsToNum(s.score, qDec) / totalScore) * 100 : (100 / d.sides.length)
                return (
                  <div
                    key={s.token}
                    className={`arena-seg seg-${SIDE_COLORS[idx % SIDE_COLORS.length]}`}
                    style={{ width: `${pct}%` }}
                    title={`${s.symbol}: ${bnb(unitsToNum(s.score, qDec), 4)} ${qSym} (${pct.toFixed(1)}%)`}
                  />
                )
              })}
            </div>

            <div className="arena-sides-grid">
              {d.sides.map((s, idx) => {
                const isWinner = !isZeroAddr(d.arena.winner) && s.token.toLowerCase() === d.arena.winner.toLowerCase()
                const isLeader = !isZeroAddr(d.arena.leader) && s.token.toLowerCase() === d.arena.leader.toLowerCase()
                const isLoser = d.arena.state === 'SETTLED' && !isWinner
                const gradPct = s.gradAmt > 0n ? Math.min(100, (unitsToNum(s.realQuote, qDec) / unitsToNum(s.gradAmt, qDec)) * 100) : 0
                const needsApprove = s.userAllowance < s.userBal
                return (
                  <div key={s.token} className={`arena-side side-${SIDE_COLORS[idx % SIDE_COLORS.length]} ${isWinner ? 'winner' : ''}`}>
                    <div className="arena-side-head">
                      <b>{s.symbol}</b>
                      <div className="check-badges">
                        {isWinner && <span className="badge gold">🏆 WINNER</span>}
                        {d.arena.state === 'ACTIVE' && isLeader && <span className="badge gold">LEADING</span>}
                        {s.graduated && <span className="badge st-claimed">GRADUATED</span>}
                        {isLoser && <span className="badge st-burning">30% REFUND OPEN</span>}
                      </div>
                    </div>
                    <div className="arena-score px num">{bnb(unitsToNum(s.score, qDec), 4)} {qSym}</div>
                    <div className="muted num">
                      Curve {bnb(unitsToNum(s.realQuote, qDec), 4)} / {bnb(unitsToNum(s.gradAmt, qDec), 2)} {qSym} ({gradPct.toFixed(1)}%) · Bonus {bnb(unitsToNum(s.bonusPool, qDec), 4)} {qSym}
                    </div>
                    <div className="muted num">
                      Token: {short(s.token)} · Captain: {isZeroAddr(s.captain) ? '—' : short(s.captain)}
                    </div>
                    <div className="check-actions">
                      <Link to={`/token/${s.token}`} className="link-btn">
                        {isLoser ? 'Inspect Token →' : 'Trade This Side →'}
                      </Link>
                      {isLoser && s.userBal > 0n && s.userRefund > 0n && (
                        <>
                          {needsApprove && (
                            <button
                              type="button"
                              className="btn-ghost"
                              disabled={busy}
                              onClick={() => sendTx({
                                to: s.token,
                                data: SEL_APPROVE + padAddr(PAD3) + padUint(s.userBal),
                                label: `approve ${s.symbol}`,
                              })}
                            >
                              1. Approve {s.symbol}
                            </button>
                          )}
                          <button
                            type="button"
                            className="btn-primary"
                            disabled={busy || needsApprove}
                            onClick={() => sendTx({
                              to: PAD3,
                              data: SEL_CLAIM_REFUND + padAddr(s.token),
                              label: `claimLoserRefund ${s.symbol}`,
                            })}
                          >
                            {needsApprove ? '2. ' : ''}{t('ar_refund_btn')} ({bnb(unitsToNum(s.userRefund, qDec), 4)} {qSym})
                          </button>
                        </>
                      )}
                    </div>
                  </div>
                )
              })}
            </div>

            {errMsg && <div className="msg-err">{errMsg}</div>}
            {txMsg && <div className="msg-ok">{txMsg}</div>}
          </div>
        </section>
      ) : routeSlug && activeCampaign && !activeCampaign.arenaId ? (
        <section className="check-card">
          <div className="check-top">
            <div className="check-brand">
              <span className="sq" />
              <span>{activeCampaign.title.toUpperCase()} // CAMPAIGN PREVIEW</span>
            </div>
            <div className="check-badges">
              {activeCampaign.featured && <span className="badge gold">FEATURED</span>}
              <span className="badge">{activeCampaign.status}</span>
              {activeCampaign.badge && <span className="badge">{activeCampaign.badge}</span>}
            </div>
          </div>
          <div className="check-body">
            {activeCampaign.bannerUrl && (
              <img
                src={activeCampaign.bannerUrl}
                alt={activeCampaign.title}
                loading="lazy"
                style={{ width: '100%', maxHeight: 180, objectFit: 'cover', borderRadius: 4, marginBottom: 10 }}
              />
            )}
            {activeCampaign.subtitle && <div className="muted">{activeCampaign.subtitle}</div>}
            {activeCampaign.bonusNote && <div className="check-usd">{activeCampaign.bonusNote}</div>}
            {activeCampaign.rules && <div className="muted">{activeCampaign.rules}</div>}
            {Array.isArray(activeCampaign.sides) && activeCampaign.sides.length > 0 && (
              <div className="arena-sides-grid">
                {activeCampaign.sides.map((s, idx) => (
                  <div key={`${s.symbol}-${idx}`} className={`arena-side side-${s.color || SIDE_COLORS[idx % SIDE_COLORS.length]}`}>
                    <div className="arena-side-head">
                      <b>{s.name} ({s.symbol})</b>
                      <span className="badge">UPCOMING</span>
                    </div>
                    {s.tagline && <div className="muted">{s.tagline}</div>}
                    {s.captain && <div className="muted num">Captain: {short(s.captain)}</div>}
                  </div>
                ))}
              </div>
            )}
            <div className="muted">On-chain Arena ID not bound yet. Once ops launches this campaign, live battle stats will appear here automatically.</div>
          </div>
        </section>
      ) : (
        <Win title={t('ar_empty_title')}>
          <div className="empty">{t('ar_empty_body')}</div>
        </Win>
      )}

      {recentIds.length > 0 && (
        <Win title={t('ar_recent_title')} flush>
          <div className="check-actions" style={{ padding: 14 }}>
            {recentIds.map((rid) => (
              <button
                key={rid}
                type="button"
                className={rid === activeId ? 'btn-primary' : 'btn-ghost'}
                onClick={() => navigate(`/arena/${rid}`)}
              >
                Arena #{rid}
              </button>
            ))}
          </div>
        </Win>
      )}
    </main>
  )
}
