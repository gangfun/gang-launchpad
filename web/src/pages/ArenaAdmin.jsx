import { useState } from 'react'
import { Link } from 'react-router-dom'
import { api } from '../api.js'
import Win from '../components/Win.jsx'

const EMPTY_FORM = {
  slug: '',
  title: '',
  subtitle: '',
  badge: '',
  bonusNote: '',
  rules: '',
  status: 'DRAFT',
  featured: false,
  sortOrder: 100,
  arenaId: '',
}

export default function ArenaAdmin() {
  const [token, setToken] = useState('')
  const [items, setItems] = useState([])
  const [loaded, setLoaded] = useState(false)
  const [form, setForm] = useState(EMPTY_FORM)
  const [editingSlug, setEditingSlug] = useState('')
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState('')
  const [err, setErr] = useState('')

  const loadList = async (tok = token, { keepMsg = false } = {}) => {
    setErr('')
    if (!keepMsg) setMsg('')
    if (!tok.trim()) return setErr('Enter ARENA_ADMIN_TOKEN first.')
    setBusy(true)
    try {
      const res = await api.adminArenaList(tok.trim())
      setItems(res.items || [])
      setLoaded(true)
    } catch (e) {
      setErr(e?.message || 'Failed to load campaigns')
    } finally {
      setBusy(false)
    }
  }

  const onSubmit = async (e) => {
    e.preventDefault()
    setErr('')
    setMsg('')
    setBusy(true)
    try {
      const payload = {
        ...form,
        sortOrder: form.sortOrder === '' ? 100 : Number(form.sortOrder),
        arenaId: form.arenaId === '' ? null : Number(form.arenaId),
      }
      if (editingSlug) {
        await api.adminArenaUpdate(token.trim(), editingSlug, payload)
        setMsg(`Updated campaign "${editingSlug}"`)
      } else {
        await api.adminArenaCreate(token.trim(), payload)
        setMsg(`Created campaign "${form.slug}"`)
      }
      setForm(EMPTY_FORM)
      setEditingSlug('')
      await loadList(token, { keepMsg: true })
    } catch (e2) {
      setErr(e2?.message || 'Save failed')
    } finally {
      setBusy(false)
    }
  }

  const onQuickStatus = async (slug, status) => {
    setBusy(true)
    setErr('')
    try {
      await api.adminArenaUpdate(token.trim(), slug, { status })
      setMsg(`Set "${slug}" -> ${status}`)
      await loadList(token, { keepMsg: true })
    } catch (e) {
      setErr(e?.message || 'Update failed')
    } finally {
      setBusy(false)
    }
  }

  const onDelete = async (slug) => {
    if (typeof window !== 'undefined' && !window.confirm(`Delete campaign "${slug}"? This removes it from the ops feed.`)) {
      return
    }
    setBusy(true)
    setErr('')
    try {
      await api.adminArenaDelete(token.trim(), slug)
      setMsg(`Deleted "${slug}"`)
      await loadList(token, { keepMsg: true })
    } catch (e) {
      setErr(e?.message || 'Delete failed')
    } finally {
      setBusy(false)
    }
  }

  return (
    <main className="wrap claim-page">
      <section className="hero claim-hero">
        <span className="tag">OPS CONSOLE · ARENA CAMPAIGNS</span>
        <h1>Arena Campaign Manager.</h1>
        <p>Configure Gang War style red-vs-blue events dynamically — no fixed schedule required. Bind any on-chain Arena ID whenever ready.</p>
        <div className="claim-lookup">
          <input
            type="password"
            value={token}
            onChange={(e) => setToken(e.target.value)}
            placeholder="Paste ARENA_ADMIN_TOKEN"
            aria-label="admin token"
          />
          <button type="button" className="claim-go" disabled={busy} onClick={() => loadList(token)}>
            Unlock Ops Console
          </button>
          <Link to="/arena" className="btn-ghost">Back to Arena →</Link>
        </div>
        {err && <div className="msg-err">{err}</div>}
        {msg && <div className="msg-ok">{msg}</div>}
      </section>

      {loaded && (
        <div className="claim-grid">
          <Win title={editingSlug ? `EDIT CAMPAIGN: ${editingSlug}` : 'NEW CAMPAIGN'}>
            <form className="claim-flow" onSubmit={onSubmit}>
              <label className="field">
                <span className="label">SLUG (e.g. deepseek-vs-claude)</span>
                <input
                  value={form.slug}
                  disabled={Boolean(editingSlug)}
                  onChange={(e) => setForm({ ...form, slug: e.target.value })}
                  required
                />
              </label>
              <label className="field">
                <span className="label">TITLE</span>
                <input value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} required />
              </label>
              <label className="field">
                <span className="label">SUBTITLE</span>
                <input value={form.subtitle} onChange={(e) => setForm({ ...form, subtitle: e.target.value })} />
              </label>
              <div className="row">
                <label className="field" style={{ flex: 1 }}>
                  <span className="label">STATUS</span>
                  <select value={form.status} onChange={(e) => setForm({ ...form, status: e.target.value })}>
                    <option value="DRAFT">DRAFT</option>
                    <option value="UPCOMING">UPCOMING</option>
                    <option value="LIVE">LIVE</option>
                    <option value="ENDED">ENDED</option>
                  </select>
                </label>
                <label className="field" style={{ flex: 1 }}>
                  <span className="label">ON-CHAIN ARENA ID (OPTIONAL)</span>
                  <input
                    value={form.arenaId}
                    onChange={(e) => setForm({ ...form, arenaId: e.target.value })}
                    placeholder="leave blank for upcoming"
                  />
                </label>
              </div>
              <div className="row">
                <label className="field" style={{ flex: 1 }}>
                  <span className="label">BADGE</span>
                  <input value={form.badge} onChange={(e) => setForm({ ...form, badge: e.target.value })} placeholder="GANG WAR S1" />
                </label>
                <label className="field" style={{ flex: 1 }}>
                  <span className="label">BONUS NOTE</span>
                  <input value={form.bonusNote} onChange={(e) => setForm({ ...form, bonusNote: e.target.value })} placeholder="1 BNB Official Seed" />
                </label>
              </div>
              <label className="field">
                <span className="label">RULES / DESCRIPTION</span>
                <input value={form.rules} onChange={(e) => setForm({ ...form, rules: e.target.value })} />
              </label>
              <div className="row" style={{ alignItems: 'center' }}>
                <label style={{ display: 'inline-flex', gap: 6, alignItems: 'center' }}>
                  <input
                    type="checkbox"
                    checked={form.featured}
                    onChange={(e) => setForm({ ...form, featured: e.target.checked })}
                    style={{ width: 'auto', height: 'auto' }}
                  />
                  Featured
                </label>
                <button type="submit" className="btn-primary" disabled={busy}>
                  {editingSlug ? 'Save Changes' : 'Create Campaign'}
                </button>
                {editingSlug && (
                  <button type="button" className="btn-ghost" onClick={() => { setEditingSlug(''); setForm(EMPTY_FORM) }}>
                    Cancel
                  </button>
                )}
              </div>
            </form>
          </Win>

          <Win title={`CAMPAIGNS (${items.length})`} flush>
            {items.length === 0 ? (
              <div className="empty">No campaigns yet.</div>
            ) : (
              <table className="tbl">
                <thead>
                  <tr>
                    <th>SLUG</th>
                    <th>STATUS</th>
                    <th>ARENA</th>
                    <th>ACTIONS</th>
                  </tr>
                </thead>
                <tbody>
                  {items.map((c) => (
                    <tr key={c.slug}>
                      <td>
                        <b>{c.title}</b>
                        <div className="muted">{c.slug}</div>
                      </td>
                      <td>{c.status}</td>
                      <td className="num">{c.arenaId ? `#${c.arenaId}` : '—'}</td>
                      <td>
                        <div className="check-actions">
                          <button
                            type="button"
                            className="link-btn"
                            onClick={() => {
                              setEditingSlug(c.slug)
                              setForm({
                                slug: c.slug,
                                title: c.title,
                                subtitle: c.subtitle || '',
                                badge: c.badge || '',
                                bonusNote: c.bonusNote || '',
                                rules: c.rules || '',
                                status: c.status,
                                featured: Boolean(c.featured),
                                sortOrder: c.sortOrder ?? 100,
                                arenaId: c.arenaId ? String(c.arenaId) : '',
                              })
                            }}
                          >
                            Edit
                          </button>
                          {c.status !== 'LIVE' && (
                            <button type="button" className="link-btn" onClick={() => onQuickStatus(c.slug, 'LIVE')}>
                              Go Live
                            </button>
                          )}
                          {c.status === 'LIVE' && (
                            <button type="button" className="link-btn" onClick={() => onQuickStatus(c.slug, 'ENDED')}>
                              End
                            </button>
                          )}
                          <button type="button" className="link-btn" onClick={() => onDelete(c.slug)}>
                            Delete
                          </button>
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </Win>
        </div>
      )}
    </main>
  )
}
