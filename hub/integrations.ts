// Atrio · Conexiones: services you log in to, shown as widgets in the HUD.
// Keys and tokens stay in hub/data/integrations.json on this PC; the page only ever sees "connected: yes/no".
import { readFileSync, writeFileSync, existsSync, mkdirSync, statSync } from 'fs'
import { join } from 'path'

type Field = { key: string; label: string; ph?: string; secret?: boolean; area?: boolean }
type Def = {
  id: string; name: string; icon: string; group: string; desc: string
  kind: 'jarvis' | 'token' | 'free' | 'oauth'
  fields?: Field[]; help?: string[]; link?: { label: string; url: string }
  ttl: number   // seconds between refreshes
}

const DEFS: Def[] = [
  { id: 'agenda', name: 'Calendario', icon: '📅', group: 'Tu día', kind: 'jarvis', ttl: 300, desc: 'Eventos de hoy y mañana de iCloud y Google Calendar (los que ya tiene JARVIS).',
    help: ['Usa los calendarios que ya conectaste en JARVIS.', 'Para añadir Google: pulsa «Conectar Google» e inicia sesión.'] },
  { id: 'spotify', name: 'Spotify', icon: '🎵', group: 'Tu día', kind: 'jarvis', ttl: 15, desc: 'Lo que suena ahora, con pausa, siguiente y anterior.',
    help: ['Usa la cuenta de Spotify que ya conectaste en JARVIS.', 'Si no está conectada: pulsa «Conectar Spotify».'] },
  { id: 'notion', name: 'Notion', icon: '📝', group: 'Tu día', kind: 'jarvis', ttl: 300, desc: 'Tus alertas pendientes de Notion (las mismas que te recuerda JARVIS).',
    help: ['Usa la integración de Notion de JARVIS (NOTION_TOKEN en su .env).'] },
  { id: 'gmail', name: 'Gmail', icon: '✉️', group: 'Tu día', kind: 'jarvis', ttl: 90, desc: 'Tus últimos correos, destacados e importantes, con buscador. Página propia: Correo.',
    help: ['Usa el mismo inicio de sesión de Google que el calendario, con permiso de solo lectura para Gmail.', '1) Activa la API de Gmail en tu proyecto de Google Cloud (botón de abajo).', '2) Pulsa «Conectar Google» y acepta el permiso de Gmail.', 'Atrio solo lee: nunca envía, borra ni cambia correos.'],
    link: { label: 'Activar API de Gmail', url: 'https://console.cloud.google.com/apis/library/gmail.googleapis.com' } },
  { id: 'whatsapp', name: 'WhatsApp', icon: '💬', group: 'Tu día', kind: 'jarvis', ttl: 60, desc: 'Tus chats con buscador; respondes desde el HUD y siempre te pide confirmación. Página propia: WhatsApp.',
    help: ['Usa la sesión de WhatsApp de JARVIS.', 'Para vincularla: pulsa «Configurar» y escanea el QR desde WhatsApp → Dispositivos vinculados.'] },
  { id: 'todoist', name: 'Todoist', icon: '✅', group: 'Tu día', kind: 'token', ttl: 120, desc: 'Tareas de hoy y atrasadas; márcalas como hechas desde el HUD.',
    fields: [{ key: 'token', label: 'Token de la API', ph: 'p. ej. 0123abcd…', secret: true }],
    help: ['Abre Todoist en la web → Ajustes → Integraciones → Desarrollador.', 'Copia el «Token de la API» y pégalo aquí.'], link: { label: 'Abrir ajustes de Todoist', url: 'https://app.todoist.com/app/settings/integrations/developer' } },
  { id: 'strava', name: 'Strava', icon: '🏃', group: 'Salud', kind: 'oauth', ttl: 600, desc: 'Tus últimos entrenamientos y la semana. Puede marcar «Gimnasio» solo cuando entrenas.',
    fields: [{ key: 'clientId', label: 'Client ID', ph: '123456' }, { key: 'clientSecret', label: 'Client Secret', secret: true }, { key: 'autoGym', label: 'Marcar «Gimnasio» al entrenar (sí/no)', ph: 'sí' }],
    help: ['Entra en strava.com/settings/api y crea una aplicación (gratis).', 'Nombre: Atrio · Sitio web: http://localhost · Dominio de devolución: localhost', 'Copia aquí el Client ID y el Client Secret, guarda y pulsa «Iniciar sesión en Strava».'],
    link: { label: 'Crear app en Strava', url: 'https://www.strava.com/settings/api' } },
  { id: 'github', name: 'GitHub', icon: '🐙', group: 'Trabajo', kind: 'token', ttl: 180, desc: 'Notificaciones sin leer, tus pull requests abiertos y lo último de tus repos.',
    fields: [{ key: 'token', label: 'Token personal', ph: 'ghp_… o github_pat_…', secret: true }],
    help: ['GitHub → Settings → Developer settings → Personal access tokens → Tokens (classic) → Generate new token.', 'Marca solo «notifications» y «read:user» (y «repo» si quieres ver repos privados).', 'Copia el token y pégalo aquí.'],
    link: { label: 'Crear token en GitHub', url: 'https://github.com/settings/tokens/new?description=Atrio%20HUB&scopes=notifications,read:user' } },
  { id: 'stripe', name: 'Stripe', icon: '💳', group: 'Negocio', kind: 'token', ttl: 300, desc: 'Ventas de hoy y del mes y el saldo. Página propia «Stripe»: varias tiendas, países, productos y horas.',
    fields: [{ key: 'token', label: 'Clave restringida (solo lectura)', ph: 'rk_live_…', secret: true }, { key: 'shopName', label: 'Nombre de la tienda', ph: 'Tienda principal' }],
    help: ['Stripe → Desarrolladores → Claves de API → «Crear clave restringida».', 'Permisos de solo LECTURA: Balance, Charges, Customers, Checkout Sessions, Products, Prices, Disputes. Nada de escritura.', 'Pega la clave rk_live_… aquí. Nunca uses la clave secreta sk_.'],
    link: { label: 'Abrir claves de Stripe', url: 'https://dashboard.stripe.com/apikeys' } },
  { id: 'myshop', name: 'Mi tienda', icon: '👟', group: 'Negocio', kind: 'token', ttl: 120, desc: 'Tu panel de admin de shop.example.com: tickets, votaciones, opiniones y suscriptores. Página propia: Mi tienda.',
    fields: [{ key: 'url', label: 'Web', ph: 'https://shop.example.com' }, { key: 'user', label: 'Usuario de admin', ph: 'admin' }, { key: 'password', label: 'Contraseña de admin', secret: true }],
    help: ['Usa el mismo usuario y contraseña que en shop.example.com/admin.', 'Se guardan solo en este PC. Atrio abre sesión igual que el panel (dura 12 h) y la renueva sola.'],
    link: { label: 'Abrir admin de Mi tienda', url: 'https://shop.example.com/admin' } },
  { id: 'tickets', name: 'Tickets', icon: '🎫', group: 'Negocio', kind: 'free', ttl: 120, desc: 'Tickets pendientes de Mi tienda y disputas de Stripe. Te avisa en el móvil cuando llega uno nuevo.',
    fields: [{ key: 'notify', label: 'Avisarme en el móvil (sí/no)', ph: 'sí' }],
    help: ['Salen del sistema de tickets de tu web Mi tienda (conéctala en su tarjeta) y de las disputas de Stripe.'] },
  { id: 'cloudflare', name: 'Cloudflare', icon: '☁️', group: 'Negocio', kind: 'token', ttl: 900, desc: 'Visitas, peticiones y amenazas bloqueadas de tus webs (example.com…).',
    fields: [{ key: 'token', label: 'Token de API', secret: true }],
    help: ['Cloudflare → Mi perfil → Tokens de API → Crear token → «Plantilla personalizada».', 'Permisos: Zona · Zona · Leer, y Zona · Analítica · Leer. Recursos de zona: todas las zonas.', 'Pega el token aquí.'],
    link: { label: 'Crear token en Cloudflare', url: 'https://dash.cloudflare.com/profile/api-tokens' } },
  { id: 'news', name: 'Noticias', icon: '📰', group: 'Mundo', kind: 'free', ttl: 900, desc: 'Titulares de tus periódicos y webs favoritas (RSS). Sin cuenta.',
    fields: [{ key: 'feeds', label: 'Fuentes RSS (una por línea)', area: true, ph: 'https://…' }],
    help: ['Ya trae El País, Última Hora y Hacker News.', 'Añade cualquier web con RSS, una dirección por línea.'] },
  { id: 'markets', name: 'Mercados', icon: '📈', group: 'Mundo', kind: 'free', ttl: 300, desc: 'Criptomonedas y bolsa con la variación de 24 h. Sin cuenta.',
    fields: [{ key: 'coins', label: 'Criptos (ids de CoinGecko)', ph: 'bitcoin, ethereum, solana' }, { key: 'stocks', label: 'Acciones (símbolos de Stooq)', ph: 'aapl.us, nvda.us, ^spx' }],
    help: ['Criptos: el nombre de CoinGecko (bitcoin, ethereum, solana, dogecoin…).', 'Acciones: símbolo de stooq.com (aapl.us, msft.us, san.es, ^spx…).'] },
  { id: 'youtube', name: 'YouTube', icon: '▶️', group: 'Mundo', kind: 'free', ttl: 1800, desc: 'Los últimos vídeos de los canales que sigues. Sin cuenta.',
    fields: [{ key: 'channels', label: 'Canales (uno por línea)', area: true, ph: '@midudev\nhttps://www.youtube.com/@veritasium' }],
    help: ['Pon el @nombre del canal o su enlace, uno por línea.'] },
]

type Store = { enabled: Record<string, boolean>; values: Record<string, Record<string, string>>; tokens: Record<string, any>; order: string[]; ytIds: Record<string, string>; seenTickets: string[]; reinstall: { at: number; reminded: number }; shops: { id: string; name: string; token: string }[] }
const DEFAULT_TICKETS = 'in:inbox is:unread (pedido OR soporte OR ticket OR devolución OR reembolso OR order OR refund OR support OR envío OR problema)'
let DIR = '', FILE = ''
let store: Store = { enabled: {}, values: {}, tokens: {}, order: [], ytIds: {}, seenTickets: [], reinstall: { at: 0, reminded: 0 }, shops: [] }
let hooks: { event: (s: string, t: string, l?: string) => void; markHabit: (id: string) => void; notify: (title: string, body: string, note?: string) => Promise<any> } = { event: () => {}, markHabit: () => {}, notify: async () => {} }

export function init(dataDir: string, h: typeof hooks) {
  DIR = dataDir; FILE = join(DIR, 'integrations.json'); hooks = h
  if (!existsSync(DIR)) mkdirSync(DIR, { recursive: true })
  try { store = { ...store, ...JSON.parse(readFileSync(FILE, 'utf8')) } } catch {}
  // free widgets on by default the first time
  if (!existsSync(FILE)) { store.enabled = { agenda: true, spotify: true, news: true, markets: true }; save() }
  store.seenTickets ||= []; store.reinstall ||= { at: 0, reminded: 0 }; store.shops ||= []
  checkReinstall(); setInterval(checkReinstall, 5 * 60_000)
}

// ── iPhone app: free Apple signing lasts 7 days → remind at 6.5 days, reset on every reinstall ──
const DAY = 86400e3, REMIND_AFTER = 6.5 * DAY, EXPIRE_AFTER = 7 * DAY
function readInstallStamp() {
  // any successful xtool install (reinstall script, or a new build installed by Claude) also counts
  for (const f of ['xt-ipa.log', 'xt-new.log', 'xt-run.log']) {
    try { const p = '//wsl.localhost/Ubuntu/tmp/' + f, t = statSync(p).mtimeMs
      if (t > store.reinstall.at + 60_000 && /Successfully installed|Installed app/i.test(readFileSync(p, 'utf8'))) { store.reinstall = { at: t, reminded: 0 }; save(); hooks.event('iPhone', 'app instalada · próximo aviso en 6,5 días') } } catch {}
  }
  try { const t = Date.parse(readFileSync(join(DIR, 'ios-installed-at'), 'utf8').trim()); if (t > store.reinstall.at) { store.reinstall = { at: t, reminded: 0 }; save(); hooks.event('iPhone', 'app reinstalada · próximo aviso en 6,5 días') } } catch {}
}
export function reinstallStatus() {
  readInstallStamp()
  const at = store.reinstall.at
  return at ? { installedAt: at, remindAt: at + REMIND_AFTER, expiresAt: at + EXPIRE_AFTER, due: Date.now() >= at + REMIND_AFTER, expired: Date.now() >= at + EXPIRE_AFTER } : { installedAt: 0 }
}
async function checkReinstall() {
  const s: any = reinstallStatus(); if (!s.installedAt || !s.due) return
  const h = new Date().getHours(); if (h < 8 || h >= 23) return                 // no 3 a.m. pings; the 7-day limit leaves room
  if (Date.now() - store.reinstall.reminded < 4 * 3600e3) return              // repeat every 4 h until done
  const left = s.expiresAt - Date.now()
  const body = s.expired ? 'La app del iPhone ha caducado. Conéctalo al PC y abre «Reinstalar Atrio» en el escritorio.'
    : `La app del iPhone caduca en ${Math.max(1, Math.round(left / 3600e3))} h. Conéctalo al PC y abre «Reinstalar Atrio» en el escritorio.`
  const r = await hooks.notify('📱 Reinstala Atrio', body, 'Recuérdale al usuario que reinstale la app Atrio del iPhone (la firma gratuita de Apple dura 7 días).')
  if (r?.ok !== false) { store.reinstall.reminded = Date.now(); save(); hooks.event('iPhone', 'aviso de reinstalar enviado') }
}
const save = () => writeFileSync(FILE, JSON.stringify(store, null, 2))
const val = (id: string, k: string) => (store.values[id]?.[k] ?? '').trim()

// ── small helpers ──
async function getJSON(url: string, init: RequestInit = {}, ms = 12000) {
  const r = await fetch(url, { ...init, signal: AbortSignal.timeout(ms) })
  const text = await r.text()
  let j: any = null; try { j = JSON.parse(text) } catch {}
  if (!r.ok) throw new Error(j?.message || j?.error?.message || j?.error || j?.errors?.[0]?.message || `HTTP ${r.status}`)
  return j ?? text
}
const JARVIS = 'http://127.0.0.1:3000'
const jarvis = (p: string, body?: any) => getJSON(JARVIS + p, body ? { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) } : {}, 15000)
const decode = (s: string) => s.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1').replace(/<[^>]+>/g, '').replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;|&apos;/g, "'").replace(/&#(\d+);/g, (_, n) => String.fromCharCode(+n)).trim()
const tag = (x: string, t: string) => { const m = x.match(new RegExp(`<${t}[^>]*>([\\s\\S]*?)</${t}>`)); return m ? decode(m[1]) : '' }

// ── fetchers: each returns the widget's data ──
const FETCH: Record<string, () => Promise<any>> = {
  agenda: async () => { const j = await jarvis('/api/widgets/agenda'); if (j.off) throw new Error(j.off); return j },
  whatsapp: async () => { const j = await jarvis('/api/widgets/whatsapp'); if (j.off) throw new Error(j.off); return { status: j.status, unread: j.unread || 0, chats: (j.chats || []).filter((c: any) => c.unread).slice(0, 8) } },
  spotify: async () => { const j = await jarvis('/api/widgets/spotify'); if (j.off) throw new Error(j.off); return j },
  gmail: async () => {
    const [c, l] = await Promise.all([jarvis('/api/widgets/gmail/counts'), jarvis('/api/widgets/gmail?filter=unread&max=8')])
    if (l.off) throw new Error(l.off); return { counts: c, messages: l.messages }
  },
  tickets: async () => {
    const [m, disputes] = await Promise.all([
      cpConfigured() ? cpFetch('/api/store-admin/overview').then((o: any) => ({ tickets: o.tickets.filter((t: any) => t.status === 'open') })).catch((e: any) => ({ off: 'Mi tienda: ' + e.message })) : Promise.resolve({ off: 'Conecta Mi tienda en Conexiones' }),
      Promise.all(shops().map(sh => stripeList('disputes', { limit: '20' }, 1, sh.token).then(d => d.filter((x: any) => /needs_response|warning_needs_response/.test(x.status)).map((x: any) => ({ ...x, shop: sh.name }))).catch(() => []))).then(a => a.flat()),
    ])
    if (m.off && !disputes.length) throw new Error(m.off)
    const mails = (m.tickets || []).map((x: any) => ({ kind: 'cp', id: 'cp' + x.id, tid: x.id, ref: x.ref, from: x.name, email: x.email, subject: `${x.ref} · ${x.subject}`, snippet: x.last || '', at: x.updated * 1000 }))
    const disp = disputes.map((d: any) => ({ kind: 'dispute', id: d.id, from: `Stripe · disputa${shops().length > 1 ? ' · ' + d.shop : ''}`, subject: `${(d.amount / 100).toLocaleString('es-ES', { style: 'currency', currency: d.currency.toUpperCase() })} · ${d.reason}`, snippet: d.evidence_details?.due_by ? 'Responder antes del ' + new Date(d.evidence_details.due_by * 1000).toLocaleDateString('es-ES') : '', at: d.created * 1000, url: 'https://dashboard.stripe.com/disputes/' + d.id }))
    const items = [...disp, ...mails].sort((a, b) => b.at - a.at)
    const fresh = items.filter(i => !store.seenTickets.includes(i.id))
    if (store.seenTickets.length && fresh.length && !/^no/i.test(val('tickets', 'notify') || 'sí'))
      hooks.notify(fresh.length === 1 ? '🎫 Nuevo ticket' : `🎫 ${fresh.length} tickets nuevos`, fresh.slice(0, 3).map(f => `${f.from}: ${f.subject}`).join(' · '))
    if (fresh.length || !store.seenTickets.length) { store.seenTickets = [...items.map(i => i.id), ...store.seenTickets].slice(0, 300); if (!store.seenTickets.length) store.seenTickets = ['-']; save() }
    return { items, mailError: m.off || '' }
  },
  myshop: async () => {
    const o = await cpFetch('/api/store-admin/overview')
    const open = o.tickets.filter((t: any) => t.status === 'open')
    return { counts: o.counts, openTickets: open.length, pendingReviews: o.pending.length, tickets: open.slice(0, 8).map((t: any) => ({ id: t.id, ref: t.ref, name: t.name, subject: t.subject, at: t.updated * 1000 })) }
  },
  notion: async () => { const j = await jarvis('/api/widgets/notion'); if (j.off) throw new Error(j.off); return j },

  todoist: async () => {
    const t = val('todoist', 'token'); if (!t) throw new Error('Falta el token')
    const h = { authorization: `Bearer ${t}` }
    let tasks: any[]
    try { tasks = (await getJSON('https://api.todoist.com/api/v1/tasks/filter?query=' + encodeURIComponent('today | overdue') + '&limit=50', { headers: h })).results }
    catch (e: any) { if (!/404|410/.test(e.message)) throw e; tasks = await getJSON('https://api.todoist.com/rest/v2/tasks?filter=' + encodeURIComponent('today | overdue'), { headers: h }) }
    const today = new Date().toLocaleDateString('sv-SE')
    return { tasks: tasks.map((x: any) => ({ id: String(x.id), content: x.content, priority: x.priority, due: x.due?.date || '', overdue: !!x.due?.date && x.due.date.slice(0, 10) < today }))
      .sort((a: any, b: any) => Number(b.overdue) - Number(a.overdue) || b.priority - a.priority) }
  },

  github: async () => {
    const t = val('github', 'token'); if (!t) throw new Error('Falta el token')
    const h = { authorization: `Bearer ${t}`, accept: 'application/vnd.github+json', 'user-agent': 'Atrio-HUB' }
    const me = await getJSON('https://api.github.com/user', { headers: h })
    const [notes, prs, events] = await Promise.all([
      getJSON('https://api.github.com/notifications?per_page=20', { headers: h }).catch(() => []),
      getJSON(`https://api.github.com/search/issues?q=${encodeURIComponent(`is:open is:pr author:${me.login}`)}&per_page=8&sort=updated`, { headers: h }).catch(() => ({ items: [], total_count: 0 })),
      getJSON(`https://api.github.com/users/${me.login}/events?per_page=30`, { headers: h }).catch(() => []),
    ])
    const commitsToday = (events as any[]).filter(e => e.type === 'PushEvent' && new Date(e.created_at).toDateString() === new Date().toDateString()).reduce((s, e) => s + (e.payload?.size || 0), 0)
    return { login: me.login, avatar: me.avatar_url, unread: (notes as any[]).length, commitsToday,
      notifications: (notes as any[]).slice(0, 6).map(n => ({ title: n.subject?.title, repo: n.repository?.full_name, type: n.subject?.type, at: Date.parse(n.updated_at) })),
      prs: (prs.items || []).map((p: any) => ({ title: p.title, repo: p.repository_url.split('/').slice(-2).join('/'), url: p.html_url, at: Date.parse(p.updated_at) })), prCount: prs.total_count || 0 }
  },

  stripe: async () => {
    const t = val('stripe', 'token'); if (!t) throw new Error('Falta la clave')
    if (/^sk_/.test(t)) throw new Error('Usa una clave restringida (rk_…) de solo lectura, no la secreta')
    const h = { authorization: `Bearer ${t}` }
    const bal = await getJSON('https://api.stripe.com/v1/balance', { headers: h })
    const day = new Date(); day.setHours(0, 0, 0, 0)
    const month = new Date(day.getFullYear(), day.getMonth(), 1)
    let sumDay = 0, sumMonth = 0, countDay = 0, cur = '', after = '', pages = 0
    do {
      const j = await getJSON(`https://api.stripe.com/v1/charges?limit=100&created[gte]=${Math.floor(+month / 1000)}${after ? '&starting_after=' + after : ''}`, { headers: h })
      for (const c of j.data) {
        if (c.status !== 'succeeded' || c.refunded) continue
        cur ||= c.currency; const amt = (c.amount - (c.amount_refunded || 0)) / 100
        sumMonth += amt; if (c.created * 1000 >= +day) { sumDay += amt; countDay++ }
      }
      after = j.has_more ? j.data[j.data.length - 1]?.id : ''
    } while (after && ++pages < 5)
    const cc = (x: any[]) => x.map((b: any) => ({ amount: b.amount / 100, currency: b.currency }))
    return { today: sumDay, countDay, month: sumMonth, currency: cur || bal.available?.[0]?.currency || 'eur', available: cc(bal.available || []), pending: cc(bal.pending || []) }
  },

  cloudflare: async () => {
    const t = val('cloudflare', 'token'); if (!t) throw new Error('Falta el token')
    const h = { authorization: `Bearer ${t}`, 'content-type': 'application/json' }
    const zones = (await getJSON('https://api.cloudflare.com/client/v4/zones?per_page=20&status=active', { headers: h })).result || []
    const since = new Date(Date.now() - 2 * 86400e3).toISOString().slice(0, 10)
    const out = await Promise.all(zones.map(async (z: any) => {
      const q = `{viewer{zones(filter:{zoneTag:"${z.id}"}){httpRequests1dGroups(limit:3,orderBy:[date_DESC],filter:{date_geq:"${since}"}){dimensions{date}sum{requests pageViews threats}uniq{uniques}}}}}`
      try {
        const j = await getJSON('https://api.cloudflare.com/client/v4/graphql', { method: 'POST', headers: h, body: JSON.stringify({ query: q }) })
        if (j.errors?.length) throw new Error(j.errors[0].message)
        const g = j.data?.viewer?.zones?.[0]?.httpRequests1dGroups || []
        const day = (i: number) => g[i] ? { date: g[i].dimensions.date, visitors: g[i].uniq.uniques, requests: g[i].sum.requests, views: g[i].sum.pageViews, threats: g[i].sum.threats } : null
        return { name: z.name, today: day(0), yesterday: day(1) }
      } catch (e: any) { return { name: z.name, error: e.message } }
    }))
    return { zones: out }
  },

  strava: async () => {
    const tok = await stravaToken()
    const h = { authorization: `Bearer ${tok}` }
    const acts = await getJSON('https://www.strava.com/api/v3/athlete/activities?per_page=15', { headers: h })
    const monday = new Date(); monday.setHours(0, 0, 0, 0); monday.setDate(monday.getDate() - ((monday.getDay() + 6) % 7))
    const week = acts.filter((a: any) => Date.parse(a.start_date) >= +monday)
    const today = new Date().toDateString(), trainedToday = acts.some((a: any) => new Date(a.start_date).toDateString() === today)
    if (trainedToday && !/^no/i.test(val('strava', 'autoGym') || 'sí')) hooks.markHabit('gym')
    return { trainedToday, weekCount: week.length, weekMinutes: Math.round(week.reduce((s: number, a: any) => s + a.moving_time, 0) / 60), weekKm: Math.round(week.reduce((s: number, a: any) => s + a.distance, 0) / 100) / 10,
      activities: acts.slice(0, 6).map((a: any) => ({ name: a.name, type: a.sport_type || a.type, at: Date.parse(a.start_date), minutes: Math.round(a.moving_time / 60), km: Math.round(a.distance / 100) / 10 })) }
  },

  news: async () => {
    const feeds = (val('news', 'feeds') || 'https://feeds.elpais.com/mrss-s/pages/ep/site/elpais.com/portada\nhttps://www.ultimahora.es/feed.rss\nhttps://hnrss.org/frontpage').split(/\s*\n\s*/).filter(f => /^https?:\/\//.test(f)).slice(0, 8)
    const all = (await Promise.all(feeds.map(async f => {
      try {
        const x = await (await fetch(f, { headers: { 'user-agent': 'Mozilla/5.0 Atrio-HUB' }, signal: AbortSignal.timeout(10000) })).text()
        const src = tag(x.split(/<item|<entry/)[0], 'title').slice(0, 40) || new URL(f).hostname
        return [...x.matchAll(/<(item|entry)[\s>][\s\S]*?<\/\1>/g)].slice(0, 8).map(m => {
          const it = m[0]; const link = tag(it, 'link') || (it.match(/<link[^>]*href="([^"]+)"/)?.[1] ?? '')
          return { title: tag(it, 'title'), link, source: src, at: Date.parse(tag(it, 'pubDate') || tag(it, 'published') || tag(it, 'updated')) || 0 }
        })
      } catch { return [] }
    }))).flat().filter(n => n.title)
    if (!all.length) throw new Error('Ninguna fuente respondió')
    return { items: all.sort((a, b) => b.at - a.at).slice(0, 20) }
  },

  markets: async () => {
    const coins = (val('markets', 'coins') || 'bitcoin, ethereum, solana').split(/[\s,]+/).filter(Boolean).slice(0, 10)
    const stocks = val('markets', 'stocks').split(/[\s,]+/).filter(Boolean).slice(0, 10)
    const out: any[] = []
    if (coins.length) {
      const j = await getJSON(`https://api.coingecko.com/api/v3/simple/price?ids=${coins.join(',')}&vs_currencies=eur&include_24hr_change=true`).catch(() => ({}))
      for (const c of coins) if (j[c]) out.push({ name: c.charAt(0).toUpperCase() + c.slice(1), price: j[c].eur, change: j[c].eur_24h_change ?? null, cur: 'EUR' })
    }
    for (const s of stocks) {
      try {
        const csv = await (await fetch(`https://stooq.com/q/l/?s=${encodeURIComponent(s)}&f=sd2t2ohlc&h&e=csv`, { signal: AbortSignal.timeout(8000) })).text()
        const [, row] = csv.trim().split(/\r?\n/); const c = row.split(',')
        const open = +c[3], close = +c[6]; if (!close) continue
        out.push({ name: s.toUpperCase(), price: close, change: open ? (close - open) / open * 100 : null, cur: '' })
      } catch {}
    }
    if (!out.length) throw new Error('Sin datos de mercados')
    return { items: out }
  },

  youtube: async () => {
    const lines = val('youtube', 'channels').split(/\s*\n\s*/).filter(Boolean).slice(0, 12)
    if (!lines.length) throw new Error('Añade algún canal')
    const vids = (await Promise.all(lines.map(async l => {
      try {
        let id = l.match(/(UC[\w-]{22})/)?.[1] || store.ytIds[l]
        if (!id) {
          const handle = l.match(/@[\w.-]+/)?.[0]; if (!handle) return []
          const page = await (await fetch(`https://www.youtube.com/${handle}`, { headers: { 'user-agent': 'Mozilla/5.0', 'accept-language': 'es' }, signal: AbortSignal.timeout(10000) })).text()
          id = page.match(/<link rel="canonical" href="https:\/\/www\.youtube\.com\/channel\/(UC[\w-]{22})"/)?.[1] || page.match(/"externalId":"(UC[\w-]{22})"/)?.[1]; if (!id) return []
          store.ytIds[l] = id; save()
        }
        const x = await (await fetch(`https://www.youtube.com/feeds/videos.xml?channel_id=${id}`, { signal: AbortSignal.timeout(10000) })).text()
        const ch = tag(x.split('<entry')[0], 'title')
        return [...x.matchAll(/<entry>[\s\S]*?<\/entry>/g)].slice(0, 4).map(m => ({ title: tag(m[0], 'title'), channel: ch, at: Date.parse(tag(m[0], 'published')), url: m[0].match(/<link[^>]*href="([^"]+)"/)?.[1], thumb: m[0].match(/<media:thumbnail url="([^"]+)"/)?.[1] }))
      } catch { return [] }
    }))).flat()
    if (!vids.length) throw new Error('No encontré esos canales')
    return { videos: vids.sort((a, b) => b.at - a.at).slice(0, 12) }
  },
}

// ── Strava OAuth (login happens in your normal browser; it comes back to localhost:18800) ──
let stravaState = ''
async function stravaToken() {
  const t = store.tokens.strava
  if (!t?.refresh_token) throw new Error('Falta iniciar sesión en Strava')
  if (t.expires_at * 1000 > Date.now() + 60000) return t.access_token
  const j = await getJSON('https://www.strava.com/oauth/token', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ client_id: val('strava', 'clientId'), client_secret: val('strava', 'clientSecret'), grant_type: 'refresh_token', refresh_token: t.refresh_token }) })
  store.tokens.strava = { ...t, access_token: j.access_token, refresh_token: j.refresh_token, expires_at: j.expires_at }; save()
  return j.access_token
}

// ── Mi tienda admin (same login as shop.example.com/admin; session cookie kept in memory, renewed on 401) ──
// Only the site's origin counts: "https://shop.example.com/admin" or "shop.example.com" both mean https://shop.example.com
const cpBase = () => { const v = String(val('myshop', 'url') || '').trim() || 'https://shop.example.com'; try { return new URL(/^https?:\/\//i.test(v) ? v : 'https://' + v).origin } catch { return 'https://shop.example.com' } }
const cpConfigured = () => !!(val('myshop', 'user') && val('myshop', 'password'))
let cpCookie = '', cpLoginAt = 0, cpLoginErr = ''
// ── Some Spanish ISPs block certain Cloudflare addresses (e.g. during LaLiga matches). Every Cloudflare edge can serve
// any Cloudflare site, so if the normal connection fails we retry through other edges, keeping the real hostname (SNI + Host).
const EDGES = ['104.21.0.1', '104.21.31.234']
const edgeHosts = new Map<string, number>() // host -> until when we go straight to an edge
// one website in detail (Sistemas): 7 days of traffic, the last 24 h by hour, top countries and cache
const cfCache = new Map<string, { at: number; v: any }>()
export async function cfZoneDetail(host: string) {
  const t = val('cloudflare', 'token'); if (!t) return null
  const hit = cfCache.get(host); if (hit && Date.now() - hit.at < 5 * 60_000) return hit.v
  const h = { authorization: `Bearer ${t}`, 'content-type': 'application/json' }
  const zones = (await getJSON('https://api.cloudflare.com/client/v4/zones?per_page=50&status=active', { headers: h })).result || []
  const z = zones.filter((z: any) => host === z.name || host.endsWith('.' + z.name)).sort((a: any, b: any) => b.name.length - a.name.length)[0]
  if (!z) return null
  const d7 = new Date(Date.now() - 7 * 86400e3).toISOString().slice(0, 10), h24 = new Date(Date.now() - 24 * 3600e3).toISOString().replace(/\.\d+Z$/, 'Z')
  const q = `{viewer{zones(filter:{zoneTag:"${z.id}"}){
    days:httpRequests1dGroups(limit:8,orderBy:[date_ASC],filter:{date_geq:"${d7}"}){dimensions{date}sum{requests pageViews threats bytes cachedBytes countryMap{clientCountryName requests}}uniq{uniques}}
    hours:httpRequests1hGroups(limit:25,orderBy:[datetime_ASC],filter:{datetime_geq:"${h24}"}){dimensions{datetime}sum{requests pageViews}uniq{uniques}}}}}`
  const j = await getJSON('https://api.cloudflare.com/client/v4/graphql', { method: 'POST', headers: h, body: JSON.stringify({ query: q }) })
  if (j.errors?.length && !j.data?.viewer?.zones?.[0]) throw new Error(j.errors[0].message)
  const zz = j.data?.viewer?.zones?.[0] || {}
  const countries: Record<string, number> = {}
  for (const d of zz.days || []) for (const c of d.sum.countryMap || []) countries[c.clientCountryName] = (countries[c.clientCountryName] || 0) + c.requests
  const v = { zone: z.name,
    days: (zz.days || []).map((d: any) => ({ date: d.dimensions.date, visitors: d.uniq.uniques, requests: d.sum.requests, views: d.sum.pageViews, threats: d.sum.threats, bytes: d.sum.bytes, cached: d.sum.cachedBytes })),
    hours: (zz.hours || []).map((x: any) => ({ at: Date.parse(x.dimensions.datetime), visitors: x.uniq.uniques, requests: x.sum.requests, views: x.sum.pageViews })),
    countries: Object.entries(countries).sort((a, b) => b[1] - a[1]).slice(0, 6).map(([cc, n]) => ({ cc, requests: n })) }
  cfCache.set(host, { at: Date.now(), v }); return v
}

export async function edgeFetch(url: string, init: any = {}, timeoutMs = 10000): Promise<Response & { viaEdge?: boolean }> {
  const u = new URL(url), host = u.hostname
  const viaEdge = async () => {
    let last: any
    for (const ip of EDGES) {
      try {
        const r: any = await fetch(`https://${ip}${u.pathname}${u.search}`, { ...init, headers: { ...(init.headers || {}), host }, tls: { serverName: host }, signal: AbortSignal.timeout(timeoutMs) })
        if (r.status === 403 && r.headers.get('server') === 'cloudflare' && !r.headers.get('cf-ray')) { last = new Error('edge 403'); continue }
        r.viaEdge = true; edgeHosts.set(host, Date.now() + 15 * 60_000); return r
      } catch (e) { last = e }
    }
    throw last
  }
  if (u.protocol === 'https:' && (edgeHosts.get(host) ?? 0) > Date.now()) { try { return await viaEdge() } catch {} }
  try { return await fetch(url, { ...init, signal: AbortSignal.timeout(timeoutMs) }) }
  catch (e: any) {
    if (u.protocol !== 'https:') throw e
    try { return await viaEdge() } catch { throw e }
  }
}
let cpLoginBusy: Promise<void> | null = null
async function cpLogin() {
  if (cpLoginBusy) return cpLoginBusy   // a login already running: wait for it instead of failing
  if (Date.now() - cpLoginAt < 20_000) { if (cpLoginErr) throw new Error(cpLoginErr); return }
  cpLoginAt = Date.now(); cpLoginErr = ''
  cpLoginBusy = cpLoginNow().catch((e: any) => { cpLoginErr = e.message; throw e }).finally(() => { cpLoginBusy = null })
  return cpLoginBusy
}
async function cpLoginNow() {
  const r = await edgeFetch(cpBase() + '/api/store-admin/login', { method: 'POST', headers: { 'content-type': 'application/json', origin: cpBase() }, body: JSON.stringify({ user: val('myshop', 'user').toLowerCase(), password: val('myshop', 'password') }) }, 15000)
  const j: any = (await r.json().catch(() => null)) || {}
  if (r.status === 404) throw new Error('No encuentro el login de admin en ' + cpBase() + ': revisa la dirección en Conexiones')
  if (!r.ok) throw new Error(j.error === 'wrong_password' ? 'Usuario o contraseña incorrectos' : j.error === 'admin_not_configured' ? 'Falta ADMIN_PASSWORD en la web' : j.error || 'HTTP ' + r.status)
  const m = (r.headers.get('set-cookie') || '').match(/store_session=([A-Za-z0-9_-]{20,})/)
  if (!m) throw new Error('La web no devolvió la sesión')
  cpCookie = m[1]
}
async function cpFetch(path: string, body?: any, raw = false): Promise<any> {
  if (!cpConfigured()) throw new Error('Conecta Mi tienda en Conexiones')
  for (let i = 0; i < 2; i++) {
    if (!cpCookie) await cpLogin()
    const r = await edgeFetch(cpBase() + path, { method: body === undefined ? 'GET' : 'POST', headers: { cookie: 'store_session=' + cpCookie, origin: cpBase(), ...(body === undefined ? {} : { 'content-type': 'application/json' }) }, body: body === undefined ? undefined : JSON.stringify(body) }, 20000)
    if (r.status === 401) { cpCookie = ''; continue }
    if (raw) return r
    const j: any = (await r.json().catch(() => null)) || {}
    if (!r.ok) { const e: any = new Error(j.message || j.error || 'HTTP ' + r.status); e.data = j; throw e }
    return j
  }
  throw new Error('La web rechaza la sesión')
}
// garment names for the votes, read from the site's own catalogue on this PC (if it's there)
let voteNames: Record<string, string> | null = null
function cpVoteNames() {
  if (voteNames) return voteNames
  voteNames = {}   // product id → name, for the vote screen
  return voteNames
}

// ── Stripe: shop page ──
// Several shops = several Stripe accounts, each with its own read-only key. The Conexiones key is the "main" shop.
function shops() {
  const main = val('stripe', 'token') ? [{ id: 'main', name: val('stripe', 'shopName') || 'Tienda principal', token: val('stripe', 'token') }] : []
  return [...main, ...store.shops]
}
const shopToken = (id?: string) => (shops().find(x => x.id === id) || shops()[0])?.token || ''
async function stripeList(what: string, params: Record<string, string>, maxPages = 1, token = shopToken()) {
  const t = token; if (!t) throw new Error('Conecta Stripe en Conexiones')
  if (/^sk_/.test(t)) throw new Error('Usa una clave restringida (rk_…)')
  const out: any[] = []; let after = '', n = 0
  do {
    const q = new URLSearchParams(params); if (after) q.set('starting_after', after)
    const j = await getJSON(`https://api.stripe.com/v1/${what}?${q}`, { headers: { authorization: `Bearer ${t}` } }, 20000)
    out.push(...j.data); after = j.has_more ? j.data[j.data.length - 1]?.id : ''
  } while (after && ++n < maxPages)
  return out
}
const shopCache: Record<string, { at: number; data: any }> = {}
async function shopStats(days: number, shopId?: string) {
  const tok = shopToken(shopId), ck = days + ':' + (shops().find(x => x.id === shopId)?.id || shops()[0]?.id)
  const c = shopCache[ck]; if (c && Date.now() - c.at < 5 * 60_000) return c.data
  const now = new Date(), start = new Date(now); start.setHours(0, 0, 0, 0); start.setDate(start.getDate() - (days - 1))
  const prevStart = new Date(+start - days * DAY), sec = (d: Date) => String(Math.floor(+d / 1000))
  const [charges, sessions, disputes, customers, bal] = await Promise.all([
    stripeList('charges', { limit: '100', 'created[gte]': sec(prevStart) }, 15, tok),
    stripeList('checkout/sessions', { limit: '100', 'created[gte]': sec(start), status: 'complete', 'expand[]': 'data.line_items' }, 5, tok).catch(() => []),
    stripeList('disputes', { limit: '30' }, 1, tok).catch(() => []),
    stripeList('customers', { limit: '100', 'created[gte]': sec(start) }, 5, tok).catch(() => []),
    getJSON('https://api.stripe.com/v1/balance', { headers: { authorization: `Bearer ${tok}` } }).catch(() => null),
  ])
  const paid = charges.filter((x: any) => x.status === 'succeeded')
  const cur = (paid[0]?.currency || bal?.available?.[0]?.currency || 'eur').toUpperCase()
  const net = (x: any) => (x.amount - (x.amount_refunded || 0)) / 100
  const inRange = paid.filter((x: any) => x.created * 1000 >= +start), prev = paid.filter((x: any) => x.created * 1000 < +start)
  const sum = (a: any[]) => a.reduce((s, x) => s + net(x), 0)
  const series: { day: string; amount: number; orders: number }[] = []
  for (let i = 0; i < days; i++) { const d = new Date(+start + i * DAY); series.push({ day: d.toLocaleDateString('sv-SE'), amount: 0, orders: 0 }) }
  const byCountry: Record<string, { amount: number; orders: number; cities: Record<string, number> }> = {}
  const hours = Array(24).fill(0), weekdays = Array(7).fill(0), methods: Record<string, number> = {}
  for (const x of inRange) {
    const d = new Date(x.created * 1000), k = d.toLocaleDateString('sv-SE'), row = series.find(s => s.day === k)
    if (row) { row.amount += net(x); row.orders++ }
    const cc = (x.billing_details?.address?.country || x.payment_method_details?.card?.country || '??').toUpperCase()
    const bc = (byCountry[cc] ??= { amount: 0, orders: 0, cities: {} }); bc.amount += net(x); bc.orders++
    const city = x.billing_details?.address?.city; if (city) bc.cities[city] = (bc.cities[city] || 0) + 1
    hours[d.getHours()]++; weekdays[(d.getDay() + 6) % 7]++
    const pm = x.payment_method_details?.card?.wallet?.type || x.payment_method_details?.card?.brand || x.payment_method_details?.type || 'otro'
    methods[pm] = (methods[pm] || 0) + 1
  }
  const products: Record<string, { qty: number; amount: number }> = {}
  for (const s of sessions) for (const li of s.line_items?.data || []) { const p = (products[li.description || 'Producto'] ??= { qty: 0, amount: 0 }); p.qty += li.quantity || 1; p.amount += (li.amount_total || 0) / 100 }
  const total = sum(inRange), prevTotal = sum(prev)
  const buyers = new Set(inRange.map((x: any) => x.billing_details?.email || x.customer || x.id))
  const data = {
    currency: cur, days, total, prevTotal, change: prevTotal ? (total - prevTotal) / prevTotal * 100 : null,
    orders: inRange.length, prevOrders: prev.length, avg: inRange.length ? total / inRange.length : 0,
    customers: buyers.size, newCustomers: customers.length,
    refunds: charges.filter((x: any) => x.created * 1000 >= +start).reduce((s: number, x: any) => s + (x.amount_refunded || 0) / 100, 0),
    failed: charges.filter((x: any) => x.created * 1000 >= +start && x.status === 'failed').length,
    series, hours, weekdays,
    countries: Object.entries(byCountry).map(([code, v]) => ({ code, amount: v.amount, orders: v.orders, cities: Object.entries(v.cities).sort((a, b) => b[1] - a[1]).slice(0, 3).map(c => c[0]) })).sort((a, b) => b.amount - a.amount),
    products: Object.entries(products).map(([name, v]) => ({ name, ...v })).sort((a, b) => b.amount - a.amount).slice(0, 10),
    methods: Object.entries(methods).map(([name, n]) => ({ name, n })).sort((a, b) => b.n - a.n),
    recent: inRange.slice(0, 12).map((x: any) => ({ id: x.id, name: x.billing_details?.name || x.billing_details?.email?.replace(/(.{2}).*@/, '$1…@') || 'Cliente', amount: net(x), country: (x.billing_details?.address?.country || x.payment_method_details?.card?.country || '').toUpperCase(), at: x.created * 1000, desc: x.description || '', refunded: !!x.amount_refunded })),
    disputes: disputes.filter((d: any) => !/won|lost|charge_refunded/.test(d.status)).map((d: any) => ({ id: d.id, amount: d.amount / 100, reason: d.reason, status: d.status, due: (d.evidence_details?.due_by || 0) * 1000 })),
    available: (bal?.available || []).map((b: any) => ({ amount: b.amount / 100, currency: b.currency.toUpperCase() })),
    pending: (bal?.pending || []).map((b: any) => ({ amount: b.amount / 100, currency: b.currency.toUpperCase() })),
    truncated: charges.length >= 1500,
  }
  shopCache[ck] = { at: Date.now(), data }; return data
}

// ── cache + status ──
const cache: Record<string, { at: number; data?: any; error?: string }> = {}
// One fetch per widget at a time; a stale widget answers with its last data at once and refreshes behind the scenes
const busy: Record<string, Promise<any> | undefined> = {}
function fetchWidget(id: string) {
  if (!busy[id]) busy[id] = (async () => {
    try { cache[id] = { at: Date.now(), data: await FETCH[id]() } }
    catch (e: any) { cache[id] = { at: Date.now(), error: String(e?.message || e).slice(0, 200) } }
    return cache[id]
  })().finally(() => { busy[id] = undefined })
  return busy[id]
}
async function refresh(id: string, force = false) {
  const d = DEFS.find(x => x.id === id); if (!d) return null
  const c = cache[id]
  if (!force && c && Date.now() - c.at < d.ttl * 1000) return c
  if (!force && c && !c.error) { fetchWidget(id).catch(() => {}); return c }
  return fetchWidget(id)
}
function configured(d: Def) {
  if (d.id === 'myshop') return cpConfigured()
  if (d.id === 'youtube') return !!val('youtube', 'channels')
  if (d.id === 'tickets') return true
  if (d.kind === 'free' || d.kind === 'jarvis') return true
  if (d.kind === 'oauth') return !!store.tokens[d.id]?.refresh_token
  return (d.fields || []).filter(f => f.secret).every(f => !!val(d.id, f.key))
}
function publicDef(d: Def, jstat: any) {
  const c = cache[d.id]
  const jarvisOn = d.id === 'gmail' ? jstat?.gmail === 'conectado' : d.id === 'agenda' ? jstat?.agendaOn : d.id === 'spotify' ? jstat?.spotifyOn : d.id === 'notion' ? jstat?.notionOn : d.id === 'whatsapp' ? jstat?.whatsappLinked : undefined
  const ok = d.kind === 'jarvis' ? !!jarvisOn : configured(d)
  return {
    id: d.id, name: d.name, icon: d.icon, group: d.group, desc: d.desc, kind: d.kind, help: d.help || [], link: d.link || null,
    fields: (d.fields || []).map(f => ({ key: f.key, label: f.label, ph: f.ph || '', secret: !!f.secret, area: !!f.area, set: !!val(d.id, f.key), value: f.secret ? '' : val(d.id, f.key) })),
    enabled: !!store.enabled[d.id], connected: ok,
    status: !ok ? (d.kind === 'jarvis' ? (!jstat ? 'JARVIS apagado' : d.id === 'gmail' && jstat.gmail === 'falta permiso' ? 'Falta el permiso de Gmail' : 'Sin conectar en JARVIS') : d.kind === 'oauth' && configured({ ...d, kind: 'token' }) ? 'Falta iniciar sesión' : 'Sin conectar')
      : c?.error ? 'Error: ' + c.error : c ? 'Funcionando' : 'Conectado',
    statusLevel: !ok ? 'off' : c?.error ? 'bad' : 'ok',
    extra: d.id === 'agenda' ? jstat?.agenda : d.id === 'spotify' ? jstat?.spotify : undefined,
  }
}

// ── HTTP: returns a Response for /api/integrations*, /api/widgets*, /oauth/* ; null otherwise ──
export async function handle(req: Request, url: URL, body: any): Promise<Response | null> {
  const p = url.pathname
  if (p === '/api/integrations') {
    const jstat = await jarvis('/api/widgets/status').catch(() => null)
    return Response.json({ list: DEFS.map(d => publicDef(d, jstat)) })
  }
  if (p === '/api/integrations/save' && req.method === 'POST') {
    const d = DEFS.find(x => x.id === body.id); if (!d) return Response.json({ error: 'no existe' }, { status: 404 })
    if (d.id === 'stripe' && /^\s*sk_/.test(String(body.values?.token ?? ''))) return Response.json({ ok: false, error: 'Esa es la clave secreta (sk_…). Usa una clave restringida rk_… de solo lectura; no la he guardado.' })
    const v = (store.values[d.id] ??= {})
    for (const f of d.fields || []) {
      const nv = body.values?.[f.key]; if (nv === undefined) continue
      const s = String(nv).slice(0, 4000)
      if (f.secret && !s.trim()) continue   // empty secret field = keep the current one
      v[f.key] = s.trim()
    }
    if (d.kind !== 'oauth') store.enabled[d.id] = true
    save(); delete cache[d.id]
    hooks.event('hub', `conexión guardada: ${d.name}`)
    const r = d.kind === 'oauth' && !store.tokens[d.id] ? null : await refresh(d.id, true)
    return Response.json({ ok: !r?.error, error: r?.error })
  }
  if (p === '/api/integrations/toggle' && req.method === 'POST') {
    if (!DEFS.some(x => x.id === body.id)) return Response.json({ error: 'no existe' }, { status: 404 })
    store.enabled[body.id] = !!body.on; save(); return Response.json({ ok: true })
  }
  if (p === '/api/integrations/order' && req.method === 'POST' && Array.isArray(body.order)) {
    store.order = body.order.filter((x: any) => DEFS.some(d => d.id === x)); save(); return Response.json({ ok: true })
  }
  if (p === '/api/integrations/disconnect' && req.method === 'POST') {
    const d = DEFS.find(x => x.id === body.id); if (!d) return Response.json({ error: 'no existe' }, { status: 404 })
    for (const f of d.fields || []) if (f.secret) delete store.values[d.id]?.[f.key]
    delete store.tokens[d.id]; store.enabled[d.id] = false; delete cache[d.id]; save()
    hooks.event('hub', `conexión quitada: ${d.name}`)
    return Response.json({ ok: true })
  }
  if (p === '/api/integrations/strava/auth-url' && req.method === 'POST') {
    const id = val('strava', 'clientId'); if (!id || !val('strava', 'clientSecret')) return Response.json({ error: 'Guarda antes el Client ID y el Client Secret' }, { status: 400 })
    stravaState = crypto.randomUUID()
    return Response.json({ url: `https://www.strava.com/oauth/authorize?${new URLSearchParams({ client_id: id, response_type: 'code', redirect_uri: 'http://localhost:18800/oauth/strava/callback', approval_prompt: 'auto', scope: 'read,activity:read', state: stravaState })}` })
  }
  // ── Mi tienda admin proxy: only the admin panel's own endpoints ──
  if (p.startsWith('/api/cp/')) {
    const sub = p.slice(7), isGet = req.method === 'GET'
    const ok = (isGet && /^\/(overview|votes|tickets\/\d+|subscribers\.csv)$/.test(sub)) || (!isGet && /^\/(tickets\/\d+|reviews\/\d+|messages\/\d+|votes\/reset)$/.test(sub))
    if (!ok) return Response.json({ error: 'no existe' }, { status: 404 })
    try {
      if (sub === '/subscribers.csv') { const r = await cpFetch('/api/store-admin/subscribers.csv', undefined, true); return new Response(await r.text(), { headers: { 'content-type': 'text/csv; charset=utf-8', 'content-disposition': 'attachment; filename="myshop-suscriptores.csv"' } }) }
      const j = await cpFetch('/api/store-admin' + sub, isGet ? undefined : body)
      if (sub === '/votes') { const n = cpVoteNames(); for (const x of [...j.items, ...(j.past || []).flatMap((r: any) => r.items)]) x.name = n[x.id] || x.id }
      if (!isGet) { delete cache.myshop; delete cache.tickets; hooks.event('mi tienda', sub.startsWith('/tickets') ? `ticket ${body.action === 'reply' ? 'respondido' : body.action || 'actualizado'}` : `admin: ${sub.slice(1)}`) }
      return Response.json(j)
    } catch (e: any) { return Response.json({ off: e.message, ...(e.data || {}) }, { status: e.data ? 400 : 200 }) }
  }
  // ── dedicated pages ──
  if (p === '/api/wa' || p === '/api/wa/chat' || p === '/api/wa/qr') {
    try { return Response.json(await jarvis('/api/widgets/whatsapp' + p.slice(7) + url.search)) } catch { return Response.json({ off: 'JARVIS no responde' }) }
  }
  if ((p === '/api/wa/send' || p === '/api/wa/link') && req.method === 'POST') {
    try { const r = await jarvis('/api/widgets/whatsapp' + p.slice(7), body); if (p.endsWith('send') && !r.error) hooks.event('whatsapp', `respondido a ${String(r.name || '').slice(0, 40)}`); return Response.json(r) }
    catch (e: any) { return Response.json({ error: 'JARVIS no responde' }, { status: 502 }) }
  }
  if (p === '/api/mail' || p === '/api/mail/msg' || p === '/api/mail/counts') {
    const sub = p === '/api/mail' ? '' : p.slice(9)
    try { return Response.json(await jarvis('/api/widgets/gmail' + sub + url.search)) } catch (e: any) { return Response.json({ off: 'JARVIS no responde', code: 'jarvis' }) }
  }
  if (p === '/api/calendar/calendars') { try { return Response.json(await jarvis('/api/widgets/agenda/calendars')) } catch (e: any) { return Response.json({ calendars: [], error: e.message }) } }
  if (/^\/api\/calendar\/(create|move|delete)$/.test(p) && req.method === 'POST') {
    try { const r = await jarvis('/api/widgets/agenda/' + p.split('/').pop(), body); delete cache.agenda; hooks.event('calendario', p.endsWith('create') ? `evento creado: ${String(body.title || '').slice(0, 60)}` : p.endsWith('move') ? 'evento movido' : 'evento borrado'); return Response.json(r) }
    catch (e: any) { return Response.json({ error: e.message }, { status: 502 }) }
  }
  if (p === '/api/calendar') {
    try { return Response.json(await jarvis('/api/widgets/agenda' + url.search)) } catch (e: any) { return Response.json({ off: 'JARVIS no responde' }) }
  }
  if (p === '/api/shops') return Response.json({ shops: shops().map(x => ({ id: x.id, name: x.name, main: x.id === 'main' })) })
  if (p === '/api/shops/add' && req.method === 'POST') {
    const name = String(body.name || '').trim().slice(0, 60), token = String(body.token || '').trim()
    if (!name || !token) return Response.json({ ok: false, error: 'Pon un nombre y la clave' })
    if (/^sk_/.test(token)) return Response.json({ ok: false, error: 'Esa es la clave secreta (sk_…). Usa una clave restringida rk_… de solo lectura; no la he guardado.' })
    if (!/^rk_(live|test)_/.test(token)) return Response.json({ ok: false, error: 'La clave debe empezar por rk_live_ o rk_test_' })
    try { await getJSON('https://api.stripe.com/v1/balance', { headers: { authorization: `Bearer ${token}` } }) } catch (e: any) { return Response.json({ ok: false, error: 'Stripe dice: ' + e.message }) }
    if (!val('stripe', 'token')) { (store.values.stripe ??= {}).token = token; store.values.stripe.shopName = name; store.enabled.stripe = true; save(); return Response.json({ ok: true, id: 'main' }) }
    const id = crypto.randomUUID().slice(0, 8); store.shops.push({ id, name, token }); save(); hooks.event('stripe', `tienda añadida: ${name}`)
    return Response.json({ ok: true, id })
  }
  if (p === '/api/shops/remove' && req.method === 'POST') {
    if (body.id === 'main') { delete store.values.stripe?.token; const next = store.shops.shift(); if (next) { store.values.stripe.token = next.token; store.values.stripe.shopName = next.name } else store.enabled.stripe = false }
    else store.shops = store.shops.filter(x => x.id !== body.id)
    for (const k in shopCache) delete shopCache[k]; delete cache.stripe; save(); return Response.json({ ok: true })
  }
  if (p === '/api/shops/rename' && req.method === 'POST') {
    const name = String(body.name || '').trim().slice(0, 60); if (!name) return Response.json({ ok: false })
    if (body.id === 'main') (store.values.stripe ??= {}).shopName = name; else { const x = store.shops.find(x => x.id === body.id); if (x) x.name = name }
    save(); return Response.json({ ok: true })
  }
  if (p === '/api/shop') {
    if (!shops().length) return Response.json({ off: 'Conecta Stripe en Conexiones (clave restringida rk_ de solo lectura).' })
    const days = [1, 7, 30, 90, 365].includes(+url.searchParams.get('days')!) ? +url.searchParams.get('days')! : 30
    try { return Response.json(await shopStats(days, url.searchParams.get('shop') || undefined)) } catch (e: any) { return Response.json({ off: 'Stripe: ' + e.message }) }
  }
  if (p === '/api/tickets') { const r = await refresh('tickets', url.searchParams.has('force')); return Response.json(r?.error ? { off: r.error } : r?.data) }
  if (p === '/api/reinstall') return Response.json(reinstallStatus())
  if (p === '/api/reinstall/done' && req.method === 'POST') { store.reinstall = { at: Date.now(), reminded: 0 }; save(); hooks.event('iPhone', 'reinstalación marcada a mano'); return Response.json(reinstallStatus()) }
  if (p === '/api/widgets/one') {
    const id = url.searchParams.get('id') || '', d = DEFS.find(x => x.id === id)
    if (!d) return Response.json({ error: 'no existe' }, { status: 404 })
    const jstat = d.kind === 'jarvis' ? await jarvis('/api/widgets/status').catch(() => null) : null
    if (!publicDef(d, jstat).connected) return Response.json({ error: 'Sin conectar' }, { status: 409 })
    const c = await refresh(id, url.searchParams.get('force') === '1')
    return Response.json({ id, name: d.name, icon: d.icon, at: c?.at, data: c?.data ?? null, error: c?.error ?? null })
  }
  if (p === '/api/widgets') {
    const order = [...store.order.filter(id => store.enabled[id]), ...DEFS.map(d => d.id).filter(id => store.enabled[id] && !store.order.includes(id))]
    const results = await Promise.all(order.map(async id => [id, await refresh(id, url.searchParams.get('force') === id)] as const))
    return Response.json({ widgets: results.map(([id, c]) => { const d = DEFS.find(x => x.id === id)!; return { id, name: d.name, icon: d.icon, at: c?.at, data: c?.data ?? null, error: c?.error ?? null } }) })
  }
  if (p === '/api/widgets/spotify/control' && req.method === 'POST') {
    try { await jarvis('/api/widgets/spotify/control', { accion: body.accion, valor: body.valor }); delete cache.spotify; return Response.json({ ok: true }) }
    catch (e: any) { return Response.json({ error: e.message }, { status: 502 }) }
  }
  if (p === '/api/widgets/todoist/close' && req.method === 'POST') {
    const t = val('todoist', 'token'), id = String(body.id || '').replace(/[^\w-]/g, '')
    if (!t || !id) return Response.json({ error: 'falta' }, { status: 400 })
    try {
      try { await getJSON(`https://api.todoist.com/api/v1/tasks/${id}/close`, { method: 'POST', headers: { authorization: `Bearer ${t}` } }) }
      catch (e: any) { if (!/404|410/.test(e.message)) throw e; await getJSON(`https://api.todoist.com/rest/v2/tasks/${id}/close`, { method: 'POST', headers: { authorization: `Bearer ${t}` } }) }
      delete cache.todoist; hooks.event('hub', 'tarea de Todoist completada'); return Response.json({ ok: true })
    } catch (e: any) { return Response.json({ error: e.message }, { status: 502 }) }
  }
  return null
}

/** Strava sends the browser back here after login. No hub key (it's your browser), but the one-time state must match. */
export async function handleOAuth(url: URL): Promise<Response | null> {
  if (url.pathname !== '/oauth/strava/callback') return null
  const page = (msg: string, ok: boolean) => new Response(`<!doctype html><meta charset="utf-8"><title>Atrio</title><body style="background:#0a0403;color:#ffe6d8;font:17px Segoe UI,system-ui;display:grid;place-items:center;height:90vh;text-align:center"><div><div style="font-size:46px">${ok ? '✓' : '⚠'}</div>${msg}<p style="opacity:.6">Ya puedes cerrar esta pestaña y volver a Atrio.</p></div>`, { status: ok ? 200 : 400, headers: { 'content-type': 'text/html; charset=utf-8' } })
  const state = url.searchParams.get('state') || ''
  if (!stravaState || state !== stravaState) return page('Este enlace de Strava no es válido o ya se usó.', false)
  stravaState = ''
  const code = url.searchParams.get('code'); if (!code) return page('Strava no dio permiso.', false)
  try {
    const j = await getJSON('https://www.strava.com/oauth/token', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ client_id: val('strava', 'clientId'), client_secret: val('strava', 'clientSecret'), code, grant_type: 'authorization_code' }) })
    store.tokens.strava = { access_token: j.access_token, refresh_token: j.refresh_token, expires_at: j.expires_at, athlete: j.athlete?.firstname || '' }
    store.enabled.strava = true; save(); delete cache.strava
    hooks.event('hub', 'Strava conectado')
    return page(`Strava conectado${j.athlete?.firstname ? ', ' + j.athlete.firstname : ''}.`, true)
  } catch (e: any) { return page('No pude conectar con Strava: ' + e.message, false) }
}
