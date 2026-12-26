// ATRIO · Banca hub: accounts & spending, subscriptions radar, orders & packages, documents vault, money coach.
//
// Safety (read-only by design):
//  - banks are read through Enable Banking (a regulated PSD2 account-information provider). The user signs up,
//    makes the app key and links each bank themselves, on the bank's own login page. ATRIO can only READ
//    balances and movements: there is no code here that moves money, pays, trades or changes anything at a bank;
//  - the Enable Banking private key stays in hub/data/banca/ on this PC and is never sent to a page;
//  - the coach only talks about budgets and saving. It never gives investment advice;
//  - documents stay in Documents\ATRIO Bóveda on this PC; deleting sends them to the Recycle Bin.
import { readFileSync, writeFileSync, existsSync, mkdirSync, readdirSync, statSync, renameSync, unlinkSync, appendFileSync } from 'node:fs'
import { join, extname, basename } from 'node:path'
import { homedir } from 'node:os'
import { createSign, randomBytes, createHash } from 'node:crypto'
import * as mailx from './mailx'

let DIR = '', CLAUDE = 'claude', event: (src: string, txt: string, lvl?: string) => void = () => {}
const VAULT = join(homedir(), 'Documents', 'ATRIO Bóveda')
const VAULT_FOLDERS = ['Identidad', 'Banco', 'Facturas', 'Nóminas', 'Seguros', 'Vehículos', 'Casa', 'Salud', 'Estudios y trabajo', 'Garantías', 'Otros']
const API = 'https://api.enablebanking.com'
const rj = (f: string, d: any) => { try { return JSON.parse(readFileSync(join(DIR, f), 'utf8')) } catch { return d } }
const wj = (f: string, v: any) => writeFileSync(join(DIR, f), JSON.stringify(v))
const J = (x: any, s = 200) => Response.json(x, { status: s })
const E = (m: string, s = 400) => J({ error: m }, s)

export function init(dataDir: string, claudeBin: string, ev: typeof event) {
  DIR = join(dataDir, 'banca'); CLAUDE = claudeBin; event = ev
  mkdirSync(DIR, { recursive: true }); mkdirSync(join(DIR, 'tx'), { recursive: true }); mkdirSync(join(DIR, 'up'), { recursive: true })
  try { mkdirSync(VAULT, { recursive: true }); for (const f of VAULT_FOLDERS) mkdirSync(join(VAULT, f), { recursive: true }) } catch {}
  setInterval(() => { if (sessions().length && Date.now() - (rj('sync.json', {}).at || 0) > 8 * 3600e3) sync('auto').catch(() => {}) }, 30 * 60e3)
}

// ── Enable Banking client ────────────────────────────────────────────────────
type Cfg = { app?: string; redirect?: string }
const cfg = (): Cfg => rj('cfg.json', {})
const KEYFILE = () => join(DIR, 'private.pem')
const keyPem = () => { try { const k = readFileSync(KEYFILE(), 'utf8'); return /PRIVATE KEY/.test(k) ? k : '' } catch { return '' } }
const b64u = (b: Buffer | string) => Buffer.from(b).toString('base64').replace(/=+$/, '').replace(/\+/g, '-').replace(/\//g, '_')
let jwtCache = { v: '', exp: 0 }
function jwt() {
  const app = cfg().app, pem = keyPem(); if (!app || !pem) throw new Error('Falta configurar Enable Banking (ID de la app y clave privada).')
  const now = Math.floor(Date.now() / 1000); if (jwtCache.v && jwtCache.exp - 120 > now) return jwtCache.v
  const head = b64u(JSON.stringify({ typ: 'JWT', alg: 'RS256', kid: app })), body = b64u(JSON.stringify({ iss: 'enablebanking.com', aud: 'api.enablebanking.com', iat: now, exp: now + 3600 }))
  const s = createSign('RSA-SHA256'); s.update(head + '.' + body)
  jwtCache = { v: head + '.' + body + '.' + b64u(s.sign(pem)), exp: now + 3600 }; return jwtCache.v
}
async function eb(method: string, path: string, body?: any) {
  const r = await fetch(API + path, { method, headers: { authorization: 'Bearer ' + jwt(), 'content-type': 'application/json' }, body: body ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(45000) })
  const t = await r.text(); let j: any = {}; try { j = JSON.parse(t) } catch {}
  if (!r.ok) throw new Error(`Banco (${r.status}): ${j.message || j.error || j.detail || t.slice(0, 160)}`)
  return j
}

type Acct = { uid: string; iban?: string; name?: string; currency?: string; product?: string }
type Sess = { id: string; aspsp: string; country: string; logo?: string; accounts: Acct[]; validUntil: string; linkedAt: number }
const sessions = (): Sess[] => rj('sessions.json', [])
const pending: Record<string, { aspsp: string; country: string; at: number }> = {}
let aspspCache: { at: number; list: any[] } = rj('aspsps.json', { at: 0, list: [] })
async function aspsps() {
  if (aspspCache.list.length && Date.now() - aspspCache.at < 864e5) return aspspCache.list
  const out: any[] = []
  for (const c of ['ES', 'DE', 'LT', 'IE', 'NL', 'FR']) {
    try { const j = await eb('GET', `/aspsps?country=${c}&psu_type=personal&service=AIS`); for (const a of j.aspsps || []) out.push({ name: a.name, country: a.country, logo: a.logo, days: Math.round((a.maximum_consent_validity || 7776000) / 86400), beta: !!a.beta }) } catch (e) { if (!out.length && c === 'ES') throw e }
  }
  aspspCache = { at: Date.now(), list: out }; wj('aspsps.json', aspspCache); return out
}

// ── Movements: normalise, categorise ─────────────────────────────────────────
export const CATS: Record<string, [string, string, string]> = {
  super: ['Supermercado', '🛒', '#34d399'], comida: ['Comer fuera', '🍔', '#fb923c'], transporte: ['Coche y transporte', '🚗', '#60a5fa'],
  casa: ['Casa y facturas', '💡', '#fbbf24'], subs: ['Suscripciones', '🔁', '#a78bfa'], compras: ['Compras', '🛍️', '#f472b6'],
  ocio: ['Ocio', '🎟️', '#f87171'], salud: ['Salud y deporte', '💪', '#2dd4bf'], viajes: ['Viajes', '✈️', '#38bdf8'],
  bizum: ['Bizum y amigos', '💸', '#c084fc'], efectivo: ['Efectivo', '🏧', '#94a3b8'], ahorro: ['Ahorro e inversión', '🐷', '#22c55e'],
  comisiones: ['Comisiones', '🏦', '#ef4444'], ingresos: ['Ingresos', '💰', '#4ade80'], traspaso: ['Entre tus cuentas', '🔄', '#64748b'], otros: ['Otros', '•', '#9ca3af'],
}
const RULES: [RegExp, string][] = [
  [/n[oó]mina|salario|payroll|salary|pensi[oó]n|devoluci[oó]n hacienda|aeat/i, 'ingresos'],
  [/traspaso|top.?up|recarga revolut|own account|entre cuentas|transferencia propia|cuenta propia|to pocket|from pocket|savings vault|hucha/i, 'traspaso'],
  [/sparplan|savings plan|plan de inversi|buy trade|kauf|compra de valores|saveback|round.?up|redondeo|ahorro autom/i, 'ahorro'],
  [/mercadona|lidl|carrefour|eroski|aldi|dia\b|alcampo|hipercor|consum|caprabo|bonpreu|spar\b|supermercad|condis|ahorramas|hiper/i, 'super'],
  [/glovo|just ?eat|uber ?eats|deliveroo|mcdonald|burger king|kfc|telepizza|domino|starbucks|restaur|bar\b|cafeter|pizzer|tapas|sushi|kebab|five guys|taco bell|100 montaditos|vips|goiko/i, 'comida'],
  [/repsol|cepsa|\bbp\b|galp|shell|petronor|gasolin|plenoil|ballenoil|parking|aparcam|peaje|autopista|itv|taller|neum[aá]tic|uber\b|cabify|bolt|taxi|emt|tib\b|renfe|metro|bus\b|bicing|bicipalma|dgt/i, 'transporte'],
  [/endesa|iberdrola|naturgy|holaluz|totalenergies|repsol luz|agua|emaya|aguas|movistar|vodafone|orange|digi\b|yoigo|masmovil|pepephone|lowi|simyo|finetwork|alquiler|comunidad|ibi\b|seguro hogar|butano/i, 'casa'],
  [/netflix|spotify|hbo|max\.com|disney|prime video|amazon prime|apple\.com\/bill|itunes|icloud|google (one|storage|play)|youtube|dazn|movistar\+|filmin|crunchyroll|chatgpt|openai|anthropic|claude\.ai|notion|adobe|microsoft 365|xbox game pass|playstation (plus|network)|nintendo|patreon|onlyfans|twitch|canva|dropbox|github|duolingo/i, 'subs'],
  [/amazon|aliexpress|shein|temu|zara|pull ?& ?bear|bershka|stradivarius|mango|primark|h&m|decathlon|el corte ingl|mediamarkt|fnac|ikea|leroy|apple store|pccomponentes|wallapop|vinted|zalando|nike|adidas|foot ?locker|jd sports/i, 'compras'],
  [/cine|yelmo|cinesa|ocine|ticketmaster|entradas|eventbrite|steam|epic games|discoteca|concierto|bolera|karting|padel|playtomic/i, 'ocio'],
  [/farmacia|cl[ií]nica|hospital|dentist|m[eé]dico|sanitas|adeslas|asisa|dkv|gimnas|gym|fitness|basic.?fit|mcfit|holmes place|crossfit|deporte|decimas|optica/i, 'salud'],
  [/ryanair|vueling|iberia|air europa|easyjet|binter|booking|airbnb|hotel|expedia|trivago|balearia|trasmed|baleària|edreams|skyscanner|aena/i, 'viajes'],
  [/bizum/i, 'bizum'],
  [/cajero|atm|retirada|cash withdrawal|reintegro/i, 'efectivo'],
  [/comisi[oó]n|fee\b|cuota (de )?mantenimiento|inter[eé]s(es)? deudor|descubierto/i, 'comisiones'],
]
const MCC: [number, number, string][] = [[5411, 5499, 'super'], [5811, 5814, 'comida'], [5541, 5542, 'transporte'], [4111, 4131, 'transporte'], [4121, 4121, 'transporte'], [7523, 7523, 'transporte'], [4900, 4900, 'casa'], [4812, 4816, 'casa'], [5912, 5912, 'salud'], [8011, 8099, 'salud'], [7997, 7997, 'salud'], [3000, 3350, 'viajes'], [4511, 4511, 'viajes'], [7011, 7011, 'viajes'], [6011, 6011, 'efectivo'], [7832, 7832, 'ocio'], [5815, 5818, 'subs']]
export type Tx = { id: string; acc: string; date: string; amount: number; currency: string; name: string; desc: string; cat: string; mcc?: number; pending?: boolean; key: string }
const mkey = (s: string) => s.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/https?:\/\/|www\.|\.com|\.es|\.net|\*.*$|\b(sl|sa|slu|inc|ltd|bv|gmbh)\b/g, ' ').replace(/[^a-z ]+/g, ' ').replace(/\s+/g, ' ').trim().split(' ').filter(w => w.length > 1).slice(0, 2).join(' ')
function catOf(t: { name: string; desc: string; amount: number; mcc?: number }, rules: Record<string, string>) {
  const k = mkey(t.name || t.desc); if (k && rules[k]) return rules[k]
  const s = `${t.name} ${t.desc}`
  for (const [rx, c] of RULES) if (rx.test(s)) { if (c === 'ingresos' && t.amount < 0) continue; return c }
  if (t.mcc) for (const [a, b, c] of MCC) if (t.mcc >= a && t.mcc <= b) return c
  return t.amount > 0 ? 'ingresos' : 'otros'
}
function norm(acc: string, x: any, rules: Record<string, string>, own: string[]): Tx {
  const dbit = x.credit_debit_indicator === 'DBIT', amt = Math.abs(+x.transaction_amount?.amount || 0) * (dbit ? -1 : 1)
  const party = dbit ? x.creditor?.name : x.debtor?.name, desc = [].concat(x.remittance_information || []).join(' ').trim() || x.note || x.bank_transaction_code?.description || ''
  const date = x.booking_date || x.value_date || x.transaction_date || ''
  const id = x.entry_reference || x.transaction_id || createHash('sha1').update(acc + date + amt + desc).digest('hex').slice(0, 16)
  const t: any = { id: String(id), acc, date, amount: Math.round(amt * 100) / 100, currency: x.transaction_amount?.currency || 'EUR', name: (party || desc.split(/ {2,}|\/|,/)[0] || '').trim().slice(0, 80), desc: desc.slice(0, 200), mcc: +x.merchant_category_code || undefined, pending: x.status && x.status !== 'BOOK' ? true : undefined }
  const cIban = (dbit ? x.creditor_account?.iban : x.debtor_account?.iban) || ''
  t.cat = cIban && own.includes(cIban.replace(/\s/g, '')) ? 'traspaso' : catOf(t, rules)
  t.key = mkey(t.name || t.desc) || 'otros'
  return t
}

const syncState = () => rj('sync.json', { at: 0, manualAt: 0, errors: [] as any[] })
let syncing: Promise<any> | null = null
async function sync(why: 'auto' | 'manual' | 'link') {
  if (syncing) return syncing
  syncing = (async () => {
    const st = syncState(), errors: any[] = [], rules = rj('rules.json', {})
    const S = sessions(), own = S.flatMap(s => s.accounts.map(a => (a.iban || '').replace(/\s/g, ''))).filter(Boolean)
    const bal: Record<string, any> = rj('balances.json', {})
    for (const s of S) for (const a of s.accounts) {
      try {
        const b = await eb('GET', `/accounts/${a.uid}/balances`)
        const pick = (b.balances || []).sort((x: any, y: any) => ['ITAV', 'CLAV', 'ITBD', 'CLBD', 'XPCD', 'OTHR'].indexOf(x.balance_type) - ['ITAV', 'CLAV', 'ITBD', 'CLBD', 'XPCD', 'OTHR'].indexOf(y.balance_type))[0]
        if (pick) bal[a.uid] = { amount: +pick.balance_amount.amount, currency: pick.balance_amount.currency, type: pick.balance_type, at: Date.now() }
        const f = join(DIR, 'tx', a.uid + '.json'); const old: Tx[] = existsSync(f) ? JSON.parse(readFileSync(f, 'utf8')) : []
        const from = old.length ? new Date(Math.max(Date.now() - 400 * 864e5, +new Date(old.filter(t => !t.pending)[0]?.date || 0) - 7 * 864e5)) : new Date(Date.now() - 395 * 864e5)
        const got: any[] = []; let ck: string | null = null, n = 0
        do {
          const q = new URLSearchParams({ date_from: from.toISOString().slice(0, 10) }); if (ck) q.set('continuation_key', ck)
          const j = await eb('GET', `/accounts/${a.uid}/transactions?${q}`); got.push(...(j.transactions || [])); ck = j.continuation_key || null
        } while (ck && ++n < 40)
        const map = new Map(old.filter(t => !t.pending).map(t => [t.id, t] as const))
        for (const x of got) { const t = norm(a.uid, x, rules, own); map.set(t.id, t) }
        writeFileSync(f, JSON.stringify([...map.values()].sort((x, y) => y.date.localeCompare(x.date))))
      } catch (e: any) { errors.push({ bank: s.aspsp, account: a.name || a.iban?.slice(-4), error: e.message }) }
    }
    wj('balances.json', bal); wj('sync.json', { ...st, at: Date.now(), manualAt: why === 'manual' ? Date.now() : st.manualAt, errors })
    if (why !== 'auto') event('banca', `movimientos actualizados${errors.length ? ` (${errors.length} con error)` : ''}`)
    return { errors }
  })().finally(() => { syncing = null })
  return syncing
}
function allTx(): Tx[] {
  const ids = new Set(sessions().flatMap(s => s.accounts.map(a => a.uid))), out: Tx[] = [], over: Record<string, string> = rj('txcat.json', {})
  for (const uid of ids) { try { for (const t of JSON.parse(readFileSync(join(DIR, 'tx', uid + '.json'), 'utf8'))) out.push(over[t.id] ? { ...t, cat: over[t.id] } : t) } catch {} }
  return out.sort((x, y) => y.date.localeCompare(x.date))
}
const spendCat = (c: string) => !['ingresos', 'traspaso', 'ahorro'].includes(c)
function accountsView() {
  const bal = rj('balances.json', {})
  return sessions().flatMap(s => s.accounts.map(a => ({ uid: a.uid, bank: s.aspsp, logo: s.logo, name: a.name || a.product || s.aspsp, iban: a.iban ? '•••• ' + a.iban.replace(/\s/g, '').slice(-4) : '', currency: a.currency || bal[a.uid]?.currency || 'EUR', balance: bal[a.uid]?.amount ?? null, session: s.id, expires: s.validUntil })))
}
function monthStats(tx: Tx[], m: string) {
  const mt = tx.filter(t => t.date.startsWith(m)), byCat: Record<string, { amount: number; n: number }> = {}, byDay: Record<string, number> = {}
  let inc = 0, out = 0, saved = 0
  for (const t of mt) {
    if (t.cat === 'traspaso') continue
    if (t.cat === 'ahorro') { saved += -t.amount; continue }
    if (t.amount > 0) { if (t.cat === 'ingresos') inc += t.amount; else { (byCat[t.cat] ??= { amount: 0, n: 0 }).amount -= t.amount; } continue }
    out += -t.amount; const c = (byCat[t.cat] ??= { amount: 0, n: 0 }); c.amount += -t.amount; c.n++
    byDay[t.date.slice(8, 10)] = (byDay[t.date.slice(8, 10)] || 0) - t.amount
  }
  const r2 = (n: number) => Math.round(n * 100) / 100
  return { month: m, income: r2(inc), spent: r2(out), saved: r2(saved), cats: Object.entries(byCat).filter(([, v]) => v.amount > 0.009).map(([k, v]) => ({ cat: k, name: CATS[k]?.[0], icon: CATS[k]?.[1], color: CATS[k]?.[2], amount: r2(v.amount), n: v.n })).sort((a, b) => b.amount - a.amount), byDay }
}
const ym = (d = new Date()) => d.toISOString().slice(0, 7)
const prevYm = (m: string, k = 1) => { const [y, mo] = m.split('-').map(Number); const d = new Date(Date.UTC(y, mo - 1 - k, 15)); return d.toISOString().slice(0, 7) }

// ── Subscriptions radar ──────────────────────────────────────────────────────
const BRANDS = ['spotify', 'netflix', 'apple', 'itunes', 'icloud', 'openai', 'chatgpt', 'anthropic', 'claude', 'google', 'youtube', 'amazon', 'prime', 'disney', 'hbo', 'dazn', 'movistar', 'filmin', 'crunchyroll', 'microsoft', 'xbox', 'playstation', 'nintendo', 'adobe', 'notion', 'canva', 'dropbox', 'github', 'duolingo', 'patreon', 'twitch', 'uber', 'glovo', 'cabify', 'bolt', 'revolut', 'vodafone', 'orange', 'digi', 'lowi', 'endesa', 'iberdrola', 'naturgy', 'mercadona', 'lidl', 'carrefour', 'zara', 'shein', 'temu', 'aliexpress', 'paypal', 'mcdonald', 'burger king', 'basic fit', 'mcfit', 'holded', 'wallapop', 'vinted']
const BRAND_ALIAS: Record<string, string> = { itunes: 'apple', icloud: 'apple', chatgpt: 'openai', claude: 'anthropic', youtube: 'google', prime: 'amazon', xbox: 'microsoft' }
const BRAND_RX = new RegExp(`\\b(${BRANDS.map(b => b.replace(' ', '\\s?')).join('|')})`, 'i')
function bkey(t: Tx) { const m = BRAND_RX.exec(`${t.name} ${t.desc}`); if (!m) return t.key; const b = m[1].toLowerCase().replace(/\s/g, ' '); return BRAND_ALIAS[b] || b }
const BRAND_NAME: Record<string, string> = { spotify: 'Spotify', apple: 'Apple', openai: 'OpenAI (ChatGPT)', anthropic: 'Anthropic (Claude)', google: 'Google', amazon: 'Amazon', netflix: 'Netflix', microsoft: 'Microsoft' }
const niceName = (k: string, t: Tx) => BRAND_NAME[k] || t.name || k

function subscriptions() {
  const tx = allTx().filter(t => t.amount < 0 && !['traspaso', 'efectivo', 'bizum', 'ahorro', 'super'].includes(t.cat) && +new Date(t.date) > Date.now() - 420 * 864e5)
  const groups: Record<string, Tx[]> = {}; for (const t of tx) (groups[bkey(t)] ??= []).push(t)
  const marks: Record<string, any> = rj('subs.json', {}), out: any[] = []
  const med = (a: number[]) => { const s = [...a].sort((x, y) => x - y); return s.length ? s[Math.floor(s.length / 2)] : 0 }
  const work: [string, Tx[], string][] = []
  for (const [k, list] of Object.entries(groups)) {
    const amts = list.map(t => -t.amount), am = med(amts)
    const mixed = amts.filter(a => Math.abs(a - am) <= Math.max(1, am * 0.2)).length / amts.length < 0.7
    if (!mixed || !(BRAND_NAME[k] || list.some(t => t.cat === 'subs'))) { work.push([k, list, '']); continue }
    // several fixed prices from one merchant (e.g. Apple bills each app separately): one subscription per price
    const byAmt: Record<string, Tx[]> = {}; for (const t of list) (byAmt[(-t.amount).toFixed(2)] ??= []).push(t)
    for (const [a, l] of Object.entries(byAmt)) if (l.length >= 2) work.push([`${k}#${a}`, l, ` · ${a.replace('.', ',')} €`])
  }
  for (const [k, list, suffix] of work) {
    if (list.length < 2 || k === 'otros') continue
    const L = [...list].sort((a, b) => a.date.localeCompare(b.date)), d = L.map(t => +new Date(t.date))
    const gaps = d.slice(1).map((x, i) => (x - d[i]) / 864e5).filter(g => g > 3), m = med(gaps); if (!gaps.length) continue
    const cad = m >= 6 && m <= 8 ? 'semanal' : m >= 26 && m <= 35 ? 'mensual' : m >= 85 && m <= 95 ? 'trimestral' : m >= 350 && m <= 380 ? 'anual' : ''
    if (!cad) continue
    const okGaps = gaps.filter(g => Math.abs(g - m) <= Math.max(4, m * 0.15)).length / gaps.length
    const amts = L.map(t => -t.amount), am = med(amts), okAmt = amts.filter(a => Math.abs(a - am) <= Math.max(1, am * 0.2)).length / amts.length
    if (okGaps < (L.some(t => t.cat === 'subs') ? 0.65 : 0.7) || okAmt < 0.7 || (cad !== 'anual' && L.length < 3 && L[0].cat !== 'subs')) continue
    const last = L[L.length - 1], since = (Date.now() - d[d.length - 1]) / 864e5
    const active = since < m * 1.6 + 5
    const perMonth = cad === 'semanal' ? am * 4.33 : cad === 'mensual' ? am : cad === 'trimestral' ? am / 3 : am / 12
    const prev = L.length > 1 ? -L[L.length - 2].amount : null
    out.push({ key: k, name: niceName(k.split('#')[0], last) + suffix, cat: last.cat, icon: CATS[last.cat]?.[1], amount: -last.amount, cadence: cad, perMonth: Math.round(perMonth * 100) / 100, perYear: Math.round(perMonth * 1200) / 100,
      next: new Date(d[d.length - 1] + m * 864e5).toISOString().slice(0, 10), last: last.date, n: L.length, active, rise: prev && -last.amount > prev * 1.03 ? Math.round((-last.amount - prev) * 100) / 100 : 0,
      history: L.slice(-12).map(t => ({ date: t.date, amount: -t.amount })), mark: marks[k]?.state || '', note: marks[k]?.note || '' })
  }
  for (const [k, v] of Object.entries(marks)) if (v.manual) out.push({ key: k, name: v.name, cat: 'subs', icon: '🔁', amount: v.amount, cadence: v.cadence, perMonth: Math.round((v.cadence === 'anual' ? v.amount / 12 : v.cadence === 'semanal' ? v.amount * 4.33 : v.cadence === 'trimestral' ? v.amount / 3 : v.amount) * 100) / 100, perYear: Math.round(v.cadence === 'anual' ? v.amount : v.cadence === 'semanal' ? v.amount * 52 : v.cadence === 'trimestral' ? v.amount * 4 : v.amount * 12), next: v.next || '', last: '', n: 0, active: true, manual: true, mark: v.state || '', note: v.note || '', history: [] })
  for (const s of out) if (!s.perYear) s.perYear = Math.round(s.perMonth * 1200) / 100
  return out.sort((a, b) => Number(b.active) - Number(a.active) || b.perMonth - a.perMonth)
}

// ── Orders & packages (from mail) ────────────────────────────────────────────
const STEP: [RegExp, string][] = [
  [/devoluci[oó]n|reembolso|refund|return(ed)? (label|request)|has devuelto/i, 'devolucion'],
  [/entregado|delivered|ha sido entregad|was delivered|entrega realizada|recogido en/i, 'entregado'],
  [/en reparto|out for delivery|llega hoy|arriving today|saldr[aá] para entrega|repartidor/i, 'reparto'],
  [/enviado|shipped|on its way|en camino|ha salido|despachado|dispatched|en tr[aá]nsito|in transit|ya va de camino/i, 'enviado'],
  [/pedido (confirmado|recibido|realizado)|confirmaci[oó]n (de|del) pedido|gracias por tu (pedido|compra)|order (confirmed|received|placed|confirmation)|thanks for your order|hemos recibido tu pedido|tu pedido n|resumen de (tu|la) compra|recibo de (tu )?compra|your receipt/i, 'pedido'],
]
const RANK: Record<string, number> = { pedido: 1, enviado: 2, reparto: 3, entregado: 4, devolucion: 5 }
const CARRIERS = ['Correos Express', 'Correos', 'SEUR', 'GLS', 'MRW', 'DHL', 'UPS', 'FedEx', 'Nacex', 'CTT', 'InPost', 'Amazon Logistics', 'Cainiao', 'Packlink', 'Celeritas', 'Zeleris', 'Envialia', 'TNT', 'Paack', 'Sending']
let ordersCache: { at: number; v: any } = { at: 0, v: null }
async function legacyGmail(days: number) {
  try {
    const q = `newer_than:${days}d (category:purchases OR subject:(pedido OR envío OR enviado OR entrega OR entregado OR order OR shipped OR delivered OR seguimiento))`
    const r = await fetch(`http://127.0.0.1:3000/api/widgets/gmail?${new URLSearchParams({ q, max: '50' })}`, { signal: AbortSignal.timeout(30000) }); const j: any = await r.json()
    return (j.messages || []).map((m: any) => ({ acc: 'gmail', uid: m.id, from: m.from || '', email: m.email || '', subject: m.subject || '', at: typeof m.at === 'number' ? m.at : +new Date(m.date || m.at || 0), text: m.snippet || '' }))
  } catch { return [] }
}
async function orders(force = false) {
  if (!force && ordersCache.v && Date.now() - ordersCache.at < 10 * 60e3) return ordersCache.v
  const r = mailx.hasAccounts() ? await mailx.recentOrderMails(45) : { mails: await legacyGmail(45), errors: [] as any[] }
  const hidden: Record<string, number> = rj('orders.json', {}), groups: Record<string, any> = {}
  for (const m of r.mails) {
    const all = `${m.subject} ${m.text}`, subj = m.subject
    if (/(\d+ ?%|descuento|rebajas|oferta|black friday|cup[oó]n|newsletter|te echamos de menos|recomendad)/i.test(subj) && !/(pedido|order) ?(n[ºo°.]|#|:)/i.test(all)) continue
    const step = STEP.find(([rx]) => rx.test(subj))?.[1] || STEP.find(([rx]) => rx.test(m.text.slice(0, 1500)))?.[1]; if (!step) continue
    const shop = (m.from || m.email.split('@')[1] || '').replace(/["']/g, '').replace(/\b(no-?reply|noreply|notificaciones|info|pedidos|orders?)\b/gi, '').replace(/\s+/g, ' ').trim().slice(0, 40) || 'Tienda'
    const oid = (all.match(/\b\d{3}-\d{7}-\d{7}\b/) || all.match(/(?:pedido|order|n[uú]mero de pedido|order number|n\.?º de pedido)\s*(?:n\.?º|#|number|:)?\s*[:#]?\s*([A-Z0-9][A-Z0-9-]{4,24})\b/i))?.slice(-1)[0]
    const trk = (all.match(/\b1Z[0-9A-Z]{16}\b/) || all.match(/(?:seguimiento|tracking|localizador|n[uú]mero de env[ií]o|tracking number|c[oó]digo de env[ií]o)[^A-Z0-9]{0,40}([A-Z]{0,4}\d[A-Z0-9]{7,28})\b/i))?.slice(-1)[0]
    const url = all.match(/https?:\/\/[^\s"'<>]*(?:track|seguimiento|tracking|localiza)[^\s"'<>]*/i)?.[0]
    const carrier = CARRIERS.find(c => new RegExp('\\b' + c.replace(' ', '\\s?') + '\\b', 'i').test(all))
    const amount = all.match(/(?:total|importe(?: total)?|order total|precio total)[^0-9€]{0,25}(?:€\s?)?(\d{1,5}[.,]\d{2})\s?(?:€|eur)?/i)?.[1]
    const key = createHash('sha1').update(shop.toLowerCase() + '|' + (oid || trk || subj.replace(/\d+/g, '').slice(0, 40))).digest('hex').slice(0, 12)
    const g = (groups[key] ??= { key, shop, orderId: oid, tracking: trk, url, carrier, amount: amount ? +amount.replace(',', '.') : null, step, at: m.at, title: subj, events: [] as any[] })
    g.events.push({ step, at: m.at, subject: subj, acc: m.acc, uid: m.uid })
    if (RANK[step] > RANK[g.step] || (RANK[step] === RANK[g.step] && m.at > g.at)) { g.step = step; g.at = Math.max(g.at, m.at) }
    g.at = Math.max(g.at, m.at); g.tracking ||= trk; g.url ||= url; g.carrier ||= carrier; g.orderId ||= oid; if (!g.amount && amount) g.amount = +amount.replace(',', '.')
  }
  const list = Object.values(groups).map((g: any) => ({ ...g, events: g.events.sort((a: any, b: any) => a.at - b.at), hidden: !!hidden[g.key], track: g.url || (g.tracking ? `https://t.17track.net/es#nums=${encodeURIComponent(g.tracking)}` : null) }))
    .sort((a: any, b: any) => (a.step === 'entregado' ? 1 : 0) - (b.step === 'entregado' ? 1 : 0) || b.at - a.at)
  ordersCache = { at: Date.now(), v: { orders: list, errors: r.errors, source: mailx.hasAccounts() ? 'cuentas' : 'gmail' } }
  return ordersCache.v
}

// ── Documents vault ──────────────────────────────────────────────────────────
const safeName = (s: string) => String(s || '').replace(/[\\/:*?"<>|\u0000-\u001f]/g, '').trim().slice(0, 140)
function vpath(folder: string, name?: string) {
  const f = safeName(folder); if (!f || f.startsWith('.')) throw new Error('Carpeta no válida')
  const d = join(VAULT, f); if (name === undefined) return d
  const n = safeName(name); if (!n || n.startsWith('.')) throw new Error('Nombre no válido'); return join(d, n)
}
function vaultList() {
  const meta: Record<string, any> = rj('vault-meta.json', {}), folders: any[] = [], files: any[] = []
  for (const d of readdirSync(VAULT, { withFileTypes: true })) {
    if (!d.isDirectory() || d.name.startsWith('.')) continue
    let n = 0
    for (const f of readdirSync(join(VAULT, d.name), { withFileTypes: true })) {
      if (!f.isFile() || f.name.startsWith('.') || /^desktop\.ini$/i.test(f.name)) continue
      const s = statSync(join(VAULT, d.name, f.name)); n++
      files.push({ folder: d.name, name: f.name, size: s.size, at: +s.mtime, ext: extname(f.name).slice(1).toLowerCase(), ...(meta[d.name + '/' + f.name] || {}) })
    }
    folders.push({ name: d.name, n })
  }
  const order = (x: string) => { const i = VAULT_FOLDERS.indexOf(x); return i < 0 ? 50 : i }
  return { path: VAULT, folders: folders.sort((a, b) => order(a.name) - order(b.name) || a.name.localeCompare(b.name, 'es')), files: files.sort((a, b) => b.at - a.at) }
}
async function recycle(f: string) {
  const q = (s: string) => "'" + s.replace(/'/g, "''") + "'"
  const p = Bun.spawn(['powershell.exe', '-NoProfile', '-NonInteractive', '-Command', `Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(${q(f)}, 'OnlyErrorDialogs', 'SendToRecycleBin')`], { stdout: 'ignore', stderr: 'pipe', windowsHide: true })
  await p.exited; if (existsSync(f)) throw new Error('No se pudo mover a la papelera')
}
// chunked uploads from the phone (base64 pieces of ~3 MB, sent in order)
const ups: Record<string, { n: number; next: number; at: number }> = {}
function chunk(b: any) {
  const id = String(b.id || ''); if (!/^[a-f0-9]{32}$/.test(id)) throw new Error('id no válido')
  const i = +b.i, n = +b.n, f = join(DIR, 'up', id); const u = (ups[id] ??= { n, next: 0, at: Date.now() })
  if (i !== u.next || n !== u.n || n > 400) throw new Error('Trozo fuera de orden')
  const buf = Buffer.from(String(b.b64 || ''), 'base64'); if (buf.length > 6e6) throw new Error('Trozo demasiado grande')
  if (i === 0 && existsSync(f)) unlinkSync(f)
  appendFileSync(f, buf); u.next++; u.at = Date.now()
  return { ok: true, done: u.next === u.n }
}
export function takeUpload(id: string) {   // finished upload → its temp file path
  const u = ups[id]; if (!/^[a-f0-9]{32}$/.test(id) || !u || u.next !== u.n) throw new Error('La subida no está completa'); delete ups[id]; return join(DIR, 'up', id)
}
export const chunkUpload = chunk

// ── Money coach (Claude, budgeting and saving only) ──────────────────────────
const jobs: Record<string, { status: string; reply?: string; error?: string; at: number }> = {}
function merchants(tx: Tx[], month: string, cat?: string, limit = 20) {
  const g: Record<string, { nombre: string; categoria: string; total: number; cargos: number; importes: number[] }> = {}
  for (const t of tx) {
    if (!t.date.startsWith(month) || t.amount >= 0 || ['traspaso', 'ahorro'].includes(t.cat) || (cat && t.cat !== cat)) continue
    const k = bkey(t), e = (g[k] ??= { nombre: niceName(k, t), categoria: CATS[t.cat]?.[0] || t.cat, total: 0, cargos: 0, importes: [] })
    e.total += -t.amount; e.cargos++; if (e.importes.length < 8) e.importes.push(-t.amount)
  }
  return Object.values(g).map(e => ({ ...e, total: Math.round(e.total * 100) / 100 })).sort((a, b) => b.total - a.total).slice(0, limit)
}
function coachContext() {
  const tx = allTx(), m = ym(), months = [m, prevYm(m), prevYm(m, 2), prevYm(m, 3), prevYm(m, 4), prevYm(m, 5)].map(x => monthStats(tx, x))
  const acc = accountsView(), plan = rj('plan.json', { budgets: {}, goals: [] }), subs = subscriptions().filter(s => s.active && s.mark !== 'ignore')
  return {
    hoy: new Date().toISOString().slice(0, 10), saldoTotal: Math.round(acc.reduce((a, x) => a + (x.balance || 0), 0)), cuentas: acc.map(a => ({ banco: a.bank, nombre: a.name, saldo: a.balance })),
    meses: months.map(x => ({ mes: x.month, ingresos: x.income, gastado: x.spent, apartadoAhorro: x.saved, porCategoria: Object.fromEntries(x.cats.map(c => [c.name, c.amount])) })),
    suscripciones: subs.map(s => ({ nombre: s.name, importe: s.amount, cada: s.cadence, alMes: s.perMonth, ultimoCargo: s.last || undefined, proximo: s.next || undefined, subida: s.rise || undefined, marcada: s.mark || undefined })),
    // per-merchant totals (no account numbers, no individual transactions)
    comercios: [m, prevYm(m)].map(x => ({ mes: x, top: merchants(tx, x) })),
    cargosCategoriaSuscripciones: [m, prevYm(m), prevYm(m, 2)].map(x => ({ mes: x, porComercio: merchants(tx, x, 'subs', 30) })),
    desgloseOtros: { mes: m, porComercio: merchants(tx, m, 'otros', 15) },
    presupuestos: Object.fromEntries(Object.entries(plan.budgets || {}).map(([k, v]) => [CATS[k]?.[0] || k, v])), objetivos: plan.goals || [],
  }
}
const COACH_RULES = `Eres el coach de dinero de ATRIO Banca. Hablas con el usuario, en español de España, cercano y directo.
Tu trabajo: presupuestos, controlar gastos, detectar fugas (suscripciones, comer fuera, compras impulsivas), fondo de emergencia, planes de ahorro con cifras y fechas, objetivos (un viaje, una moto…), y hábitos.
Usa SIEMPRE sus números reales (te los paso en JSON). Tienes los nombres: suscripciones detectadas, gasto por comercio (comercios), cada cargo de la categoría Suscripciones por comercio y mes, y el desglose de Otros. Nombra los comercios concretos; nunca digas que no tienes la lista si está en los datos. Da cifras concretas: cuánto, cada cuándo y en qué fecha llegaría.
Límites estrictos: NO das asesoramiento de inversión. No recomiendes ni compares acciones, ETF, fondos, criptomonedas, planes de pensiones ni productos financieros concretos, ni digas cuánto invertir ni dónde. Si te lo pide, di en una frase que eso no lo puedes aconsejar y que lo consulte con un asesor financiero autorizado, y vuelve al ahorro y al presupuesto. No le pidas contraseñas ni datos bancarios. No puedes mover dinero ni hacer pagos.
Formato: breve (máximo ~170 palabras), viñetas cortas, sin tablas ni encabezados markdown grandes. Termina con un paso concreto para hoy.`
function coach(q: string, history: any[]) {
  const id = randomBytes(8).toString('hex'); jobs[id] = { status: 'run', at: Date.now() }
  for (const [k, v] of Object.entries(jobs)) if (Date.now() - v.at > 3600e3) delete jobs[k]
  const conv = (history || []).slice(-6).map((h: any) => `${h.role === 'user' ? 'Usuario' : 'Coach'}: ${String(h.text || '').slice(0, 1200)}`).join('\n')
  const prompt = `Datos del usuario (JSON):\n${JSON.stringify(coachContext())}\n\n${conv ? 'Conversación hasta ahora:\n' + conv + '\n\n' : ''}el usuario: ${q.slice(0, 1500)}\nCoach:`
  const cwd = join(DIR, 'coach'); mkdirSync(cwd, { recursive: true })
  ;(async () => {
    try {
      const p = Bun.spawn([CLAUDE, '-p', prompt, '--output-format', 'text', '--model', 'sonnet', '--append-system-prompt', COACH_RULES, '--strict-mcp-config',
        '--disallowedTools', 'Bash', 'Edit', 'Write', 'Read', 'Glob', 'Grep', 'WebFetch', 'WebSearch', 'NotebookEdit', 'Task', 'TodoWrite'], { cwd, stdout: 'pipe', stderr: 'pipe', stdin: 'ignore', windowsHide: true })
      const timer = setTimeout(() => { try { p.kill() } catch {} }, 180000)
      const [out, err, code] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]); clearTimeout(timer)
      jobs[id] = code === 0 && out.trim() ? { status: 'done', reply: out.trim(), at: Date.now() } : { status: 'error', error: (err || out).trim().split('\n').pop()?.slice(0, 200) || 'El coach no respondió', at: Date.now() }
    } catch (e: any) { jobs[id] = { status: 'error', error: e.message, at: Date.now() } }
  })()
  return id
}

// ── HTTP ─────────────────────────────────────────────────────────────────────
export async function handle(req: Request, url: URL, body: any): Promise<Response | null> {
  const p = url.pathname
  if (!p.startsWith('/api/bank/') && !p.startsWith('/api/vault/') && p !== '/api/up/chunk') return null
  const post = req.method === 'POST'
  try {
    if (p === '/api/up/chunk' && post) return J(chunk(body))
    // setup & linking
    if (p === '/api/bank/status' && !post) {
      const c = cfg(), st = syncState()
      return J({ app: c.app || '', hasPem: !!keyPem(), pemPath: KEYFILE(), redirect: c.redirect || (process.env.ATRIO_URL || 'https://origen.example.com') + '/banco-listo', ready: !!(c.app && keyPem()),
        banks: sessions().map(s => ({ id: s.id, aspsp: s.aspsp, country: s.country, logo: s.logo, accounts: s.accounts.length, validUntil: s.validUntil, expired: +new Date(s.validUntil) < Date.now() })),
        syncAt: st.at || null, syncing: !!syncing, errors: st.errors || [] })
    }
    if (p === '/api/bank/setup' && post) {
      const app = String(body.app || '').trim(); if (!/^[0-9a-f-]{20,60}$/i.test(app)) return E('El ID de la aplicación no parece válido (es un código como 1a2b3c4d-…)')
      const redirect = String(body.redirect || '').trim() || cfg().redirect || (process.env.ATRIO_URL || 'https://origen.example.com') + '/banco-listo'
      if (!/^https:\/\/[^\s]+$/.test(redirect)) return E('La dirección de vuelta debe empezar por https://')
      wj('cfg.json', { ...cfg(), app, redirect }); jwtCache = { v: '', exp: 0 }
      if (!keyPem()) return J({ ok: true, warn: 'Falta el archivo de la clave privada: guárdalo como ' + KEYFILE() })
      await aspsps(); event('banca', 'Enable Banking configurado'); return J({ ok: true })
    }
    if (p === '/api/bank/aspsps' && !post) return J({ list: await aspsps() })
    if (p === '/api/bank/link' && post) {
      const list = await aspsps(), a = list.find((x: any) => x.name === body.aspsp && x.country === body.country); if (!a) return E('Banco no encontrado')
      const state = randomBytes(16).toString('hex'); pending[state] = { aspsp: a.name, country: a.country, at: Date.now() }
      const days = Math.min(180, a.days || 90), redirect = cfg().redirect || (process.env.ATRIO_URL || 'https://origen.example.com') + '/banco-listo'
      const j = await eb('POST', '/auth', { access: { valid_until: new Date(Date.now() + days * 864e5).toISOString() }, aspsp: { name: a.name, country: a.country }, state, redirect_url: redirect, psu_type: 'personal', language: 'es' })
      return J({ url: j.url, prefix: redirect })
    }
    if (p === '/api/bank/finish' && post) {
      const u = new URL(String(body.url || '')), code = u.searchParams.get('code'), state = u.searchParams.get('state') || ''
      if (u.searchParams.get('error')) return E('El banco canceló la conexión: ' + (u.searchParams.get('error_description') || u.searchParams.get('error')))
      const pd = pending[state]; if (!code || !pd || Date.now() - pd.at > 30 * 60e3) return E('Esta conexión ha caducado. Vuelve a empezar.')
      delete pending[state]
      const s = await eb('POST', '/sessions', { code })
      const logo = (await aspsps()).find((x: any) => x.name === pd.aspsp && x.country === pd.country)?.logo
      const sess: Sess = { id: s.session_id, aspsp: pd.aspsp, country: pd.country, logo, validUntil: s.access?.valid_until || '', linkedAt: Date.now(),
        accounts: (s.accounts || []).map((a: any) => ({ uid: a.uid, iban: a.account_id?.iban, name: a.name || a.product || a.details, currency: a.currency, product: a.product })) }
      wj('sessions.json', [...sessions().filter(x => !(x.aspsp === sess.aspsp && x.country === sess.country)), sess])
      event('banca', `${pd.aspsp} conectado (${sess.accounts.length} cuentas, solo lectura)`)
      sync('link').catch(() => {}); return J({ ok: true, bank: pd.aspsp, accounts: sess.accounts.length })
    }
    if (p === '/api/bank/unlink' && post) {
      const s = sessions().find(x => x.id === body.id); if (!s) return E('No encontrado', 404)
      try { await eb('DELETE', `/sessions/${s.id}`) } catch {}
      for (const a of s.accounts) { try { unlinkSync(join(DIR, 'tx', a.uid + '.json')) } catch {} }
      wj('sessions.json', sessions().filter(x => x.id !== s.id)); event('banca', `${s.aspsp} desconectado`); return J({ ok: true })
    }
    if (p === '/api/bank/sync' && post) {
      if (!sessions().length) return E('Aún no has conectado ningún banco')
      if (Date.now() - (syncState().manualAt || 0) < 20 * 60e3) return J({ ok: true, skipped: 'Actualizado hace poco: los bancos limitan las consultas.' })
      return J({ ok: true, ...(await sync('manual')) })
    }
    // data
    if (p === '/api/bank/overview' && !post) {
      if (sessions().length && Date.now() - (syncState().at || 0) > 8 * 3600e3) sync('auto').catch(() => {})
      const tx = allTx(), m = url.searchParams.get('month') || ym(), plan = rj('plan.json', { budgets: {}, goals: [] })
      const cur = monthStats(tx, m), prev = monthStats(tx, prevYm(m)), hist = Array.from({ length: 6 }, (_, i) => monthStats(tx, prevYm(m, 5 - i))).map(x => ({ month: x.month, spent: x.spent, income: x.income, saved: x.saved }))
      const day = m === ym() ? new Date().getDate() : 31, prevSameDay = Object.entries(prev.byDay).filter(([d]) => +d <= day).reduce((a, [, v]) => a + v, 0)
      return J({ accounts: accountsView(), total: accountsView().reduce((a, x) => a + (x.balance || 0), 0), month: cur, prev: { spent: prev.spent, toDay: Math.round(prevSameDay * 100) / 100, cats: prev.cats }, hist,
        recent: tx.filter(t => t.date.startsWith(m)).slice(0, 25), budgets: plan.budgets || {}, goals: plan.goals || [], cats: CATS, syncAt: syncState().at || null, hasData: tx.length > 0 })
    }
    if (p === '/api/bank/tx' && !post) {
      const q = (url.searchParams.get('q') || '').toLowerCase(), cat = url.searchParams.get('cat') || '', m = url.searchParams.get('month') || '', acc = url.searchParams.get('acc') || '', page = +(url.searchParams.get('page') || 0)
      const list = allTx().filter(t => (!q || `${t.name} ${t.desc}`.toLowerCase().includes(q)) && (!cat || t.cat === cat) && (!m || t.date.startsWith(m)) && (!acc || t.acc === acc))
      return J({ tx: list.slice(page * 60, page * 60 + 60), more: list.length > (page + 1) * 60, total: Math.round(list.reduce((a, t) => a + t.amount, 0) * 100) / 100, n: list.length })
    }
    if (p === '/api/bank/tx/cat' && post) {
      const cat = String(body.cat || ''); if (!CATS[cat]) return E('Categoría no válida')
      const t = allTx().find(x => x.id === body.id); if (!t) return E('Movimiento no encontrado', 404)
      const over = rj('txcat.json', {}); over[t.id] = cat; wj('txcat.json', over)
      if (body.all) { const rules = rj('rules.json', {}); rules[t.key] = cat; wj('rules.json', rules); for (const x of allTx()) if (x.key === t.key) over[x.id] = cat; wj('txcat.json', over) }
      return J({ ok: true })
    }
    if (p === '/api/bank/plan' && !post) return J(rj('plan.json', { budgets: {}, goals: [] }))
    if (p === '/api/bank/plan' && post) {
      const cur = rj('plan.json', { budgets: {}, goals: [] })
      if (body.budgets) cur.budgets = Object.fromEntries(Object.entries(body.budgets).filter(([k, v]) => CATS[k] && +(v as any) > 0).map(([k, v]) => [k, Math.round(+(v as any))]))
      if (body.goals) cur.goals = (body.goals as any[]).slice(0, 12).map(g => ({ id: String(g.id || randomBytes(4).toString('hex')), name: String(g.name || 'Objetivo').slice(0, 40), emoji: String(g.emoji || '🎯').slice(0, 4), target: Math.max(1, +g.target || 0), saved: Math.max(0, +g.saved || 0), date: String(g.date || '').slice(0, 10) }))
      wj('plan.json', cur); return J({ ok: true })
    }
    if (p === '/api/bank/subs' && !post) {
      const s = subscriptions(), act = s.filter(x => x.active && x.mark !== 'ignore')
      return J({ subs: s, perMonth: Math.round(act.reduce((a, x) => a + x.perMonth, 0) * 100) / 100, perYear: Math.round(act.reduce((a, x) => a + x.perYear, 0)), hasData: allTx().length > 0 })
    }
    if (p === '/api/bank/subs/mark' && post) {
      const k = String(body.key || '').slice(0, 60); if (!k) return E('Falta')
      const m = rj('subs.json', {})
      if (body.add) m['manual-' + randomBytes(3).toString('hex')] = { manual: true, name: String(body.name || '').slice(0, 40), amount: +body.amount || 0, cadence: ['semanal', 'mensual', 'trimestral', 'anual'].includes(body.cadence) ? body.cadence : 'mensual', next: String(body.next || '').slice(0, 10) }
      else if (body.remove) delete m[k]
      else m[k] = { ...(m[k] || {}), state: ['cancel', 'ignore', 'keep', ''].includes(body.state) ? body.state : '', note: String(body.note ?? m[k]?.note ?? '').slice(0, 120) }
      wj('subs.json', m); return J({ ok: true })
    }
    if (p === '/api/bank/orders' && !post) {
      const run = orders(url.searchParams.get('force') === '1'); run.catch(() => {})
      const r = await Promise.race([run, new Promise(res => setTimeout(() => res(null), 24000))])
      return J(r || { ...(ordersCache.v || { orders: [], errors: [] }), loading: true })
    }
    if (p === '/api/bank/orders/hide' && post) { const h = rj('orders.json', {}); if (body.hide) h[String(body.key).slice(0, 20)] = Date.now(); else delete h[String(body.key)]; wj('orders.json', h); if (ordersCache.v) ordersCache.v.orders.forEach((o: any) => { if (o.key === body.key) o.hidden = !!body.hide }); return J({ ok: true }) }
    if (p === '/api/bank/coach' && post) { const q = String(body.q || '').trim(); if (!q) return E('Escribe algo'); return J({ job: coach(q, body.history || []) }) }
    if (p === '/api/bank/coach/job' && !post) { const j = jobs[url.searchParams.get('id') || '']; return j ? J(j) : E('No encontrado', 404) }
    // vault
    if (p === '/api/vault/list' && !post) return J(vaultList())
    if (p === '/api/vault/file' && !post) {
      const f = vpath(url.searchParams.get('f') || '', url.searchParams.get('n') || ''); if (!existsSync(f)) return E('No existe', 404)
      const M: Record<string, string> = { pdf: 'application/pdf', jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', heic: 'image/heic', webp: 'image/webp', txt: 'text/plain' }
      return new Response(Bun.file(f), { headers: { 'content-type': M[extname(f).slice(1).toLowerCase()] || 'application/octet-stream', 'content-length': String(statSync(f).size), 'cache-control': 'no-store', 'content-disposition': `attachment; filename*=UTF-8''${encodeURIComponent(basename(f))}` } })
    }
    if (p === '/api/vault/save' && post) {   // a finished chunked upload → the vault
      const tmp = takeUpload(String(body.up || '')); let to = vpath(body.folder, body.name); mkdirSync(vpath(body.folder), { recursive: true })
      for (let i = 2; existsSync(to) && i < 99; i++) to = vpath(body.folder, basename(safeName(body.name), extname(body.name)) + ` (${i})` + extname(body.name))
      renameSync(tmp, to); if (body.expires) { const m = rj('vault-meta.json', {}); m[`${safeName(body.folder)}/${basename(to)}`] = { expires: String(body.expires).slice(0, 10) }; wj('vault-meta.json', m) }
      event('banca', `documento guardado en la bóveda: ${basename(to)}`); return J({ ok: true, name: basename(to) })
    }
    if (p === '/api/vault/meta' && post) {
      const k = `${safeName(body.folder)}/${safeName(body.name)}`; if (!existsSync(vpath(body.folder, body.name))) return E('No existe', 404)
      const m = rj('vault-meta.json', {}); m[k] = { ...(m[k] || {}), expires: body.expires ? String(body.expires).slice(0, 10) : undefined, note: body.note !== undefined ? String(body.note).slice(0, 200) : m[k]?.note }; wj('vault-meta.json', m); return J({ ok: true })
    }
    if (p === '/api/vault/move' && post) {
      const f = vpath(body.folder, body.name); if (!existsSync(f)) return E('No existe', 404)
      const nf = safeName(body.toFolder || body.folder); mkdirSync(vpath(nf), { recursive: true }); const to = vpath(nf, body.toName || body.name)
      if (to !== f && existsSync(to)) return E('Ya hay un documento con ese nombre')
      renameSync(f, to); const m = rj('vault-meta.json', {}), ok = `${safeName(body.folder)}/${safeName(body.name)}`; if (m[ok]) { m[`${nf}/${basename(to)}`] = m[ok]; delete m[ok]; wj('vault-meta.json', m) }
      return J({ ok: true })
    }
    if (p === '/api/vault/folder' && post) { const d = vpath(body.name); if (existsSync(d)) return E('Ya existe'); mkdirSync(d); return J({ ok: true }) }
    if (p === '/api/vault/trash' && post) { const f = vpath(body.folder, body.name); if (!existsSync(f)) return E('No existe', 404); await recycle(f); event('banca', `documento a la papelera: ${body.name}`); return J({ ok: true }) }
    return E('no existe', 404)
  } catch (e: any) { return E(e?.message || String(e), 500) }
}
