import { resolvePlatform } from './target.js'

function esc(s) {
  return String(s ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;')
}

function formatCountdown(deadlineSec, nowSec = Math.floor(Date.now() / 1000)) {
  const d = Number(deadlineSec)
  if (!d || d <= nowSec) return 'EXPIRED -> 100% AUTO BURN'
  const rem = d - nowSec
  const days = Math.floor(rem / 86400)
  const hours = Math.floor((rem % 86400) / 3600)
  const mins = Math.floor((rem % 3600) / 60)
  if (days > 0) return `${days}D ${hours}H LEFT -> ELSE 100% AUTO BUYBACK & BURN`
  return `${hours}H ${mins}M LEFT -> ELSE 100% AUTO BUYBACK & BURN`
}

const STATUS_META = {
  PENDING: { color: '#FCD535', text: 'UNCLAIMED ON-CHAIN CHECK' },
  CLAIM_REQUESTED: { color: '#0ECB81', text: '6H PUBLIC CHALLENGE WINDOW' },
  CLAIMED: { color: '#0ECB81', text: 'CLAIMED BY VERIFIED TARGET' },
  BURNING: { color: '#F6465D', text: 'EXPIRED · 100% BUYBACK & BURN' },
}

/**
 * Generates a 1200x630 OpenGraph-ready SVG on-chain check card for X / Binance Square / GitHub sharing.
 */
export function renderCheckCardSvg({
  platform = 'github',
  target = 'unknown',
  amount = '0.00',
  symbol = 'BNB',
  usd = '',
  status = 'PENDING',
  deadline = 0,
  tokenCount = 1,
  fullBounty = true,
  nowSec = Math.floor(Date.now() / 1000),
}) {
  let plat = { slug: 'x', label: 'X' }
  try {
    plat = resolvePlatform(platform)
  } catch {
    // fallback label
  }
  const st = STATUS_META[String(status).toUpperCase()] ?? STATUS_META.PENDING
  const displayTarget = plat.slug === 'github' ? String(target) : `@${String(target).replace(/^@+/, '')}`
  const amountLine = `${esc(amount)} ${esc(symbol)}`
  const usdLine = usd ? `≈ $${esc(usd)}` : ''
  const footerLine =
    String(status).toUpperCase() === 'PENDING'
      ? formatCountdown(deadline, nowSec)
      : st.text
  const urlLine = `gang.fun/claim/${esc(plat.slug)}/${esc(String(target).replace(/^@+/, ''))}`
  const badge = fullBounty ? '100% FULL BOUNTY' : `${esc(tokenCount)} TOKEN${Number(tokenCount) === 1 ? '' : 'S'}`

  return `<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="630" viewBox="0 0 1200 630">
  <defs>
    <pattern id="grid" width="30" height="30" patternUnits="userSpaceOnUse">
      <path d="M 30 0 L 0 0 0 30" fill="none" stroke="#181818" stroke-width="1"/>
    </pattern>
  </defs>
  <rect width="1200" height="630" fill="#080808"/>
  <rect width="1200" height="630" fill="url(#grid)"/>

  <!-- outer check frame -->
  <rect x="44" y="44" width="1112" height="542" fill="#0E0E0E" stroke="#303030" stroke-width="3"/>
  <rect x="56" y="56" width="1088" height="518" fill="none" stroke="#FCD535" stroke-width="1.5" stroke-dasharray="6 4"/>

  <!-- top header bar -->
  <rect x="56" y="56" width="1088" height="64" fill="#141414"/>
  <rect x="80" y="80" width="16" height="16" fill="#FCD535"/>
  <text x="110" y="95" fill="#FCD535" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="22" font-weight="700" letter-spacing="3">GANG.FUN // ON-CHAIN BOUNTY CHECK</text>
  <rect x="890" y="70" width="230" height="36" fill="${st.color}"/>
  <text x="1005" y="94" text-anchor="middle" fill="#080808" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="16" font-weight="700">${esc(badge)}</text>

  <!-- pay to row -->
  <text x="88" y="182" fill="#929292" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="18" letter-spacing="2">PAY TO THE ORDER OF</text>
  <rect x="330" y="158" width="165" height="32" fill="#1A1A1A" stroke="#303030" stroke-width="1.5"/>
  <text x="412" y="180" text-anchor="middle" fill="#FCD535" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="16" font-weight="700">${esc(plat.label.toUpperCase())}</text>

  <text x="88" y="254" fill="#E6E6E6" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="48" font-weight="700">${esc(displayTarget)}</text>
  <line x1="88" y1="274" x2="1112" y2="274" stroke="#303030" stroke-width="2"/>

  <!-- giant amount box -->
  <text x="88" y="326" fill="#929292" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="18" letter-spacing="2">WAITING IN SMART CONTRACT VAULT (BSC)</text>
  <text x="88" y="418" fill="#FCD535" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="84" font-weight="700">${amountLine}</text>
  <text x="88" y="458" fill="#0ECB81" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="24" font-weight="600">${usdLine}</text>

  <!-- countdown & url footer -->
  <rect x="88" y="486" width="1024" height="58" fill="#141414" stroke="${st.color}" stroke-width="2"/>
  <text x="110" y="522" fill="${st.color}" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="20" font-weight="700">${esc(footerLine)}</text>
  <text x="1092" y="522" text-anchor="end" fill="#E6E6E6" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="18">${urlLine}</text>
</svg>`
}
