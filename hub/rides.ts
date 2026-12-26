// ATRIO · Rutas: car and motorbike rides recorded by the iPhone app, kept on this PC.
// API contract: RUTAS-API.md. The iPhone reaches /api/rides* and /api/live* through VisionClaude's /app/* proxy;
// the public live map (/live/<id>) is served through VisionClaude too, with no key: the 32-hex id is the secret.
import { readFileSync, writeFileSync, existsSync, mkdirSync, renameSync, unlinkSync } from 'fs'
import { join } from 'path'
import { randomBytes } from 'crypto'

type Pt = [number, number, number, number, number, number?]   // t ms, lat, lon, alt m, speed m/s, hacc m
export type Summary = {
  id: string; mode: 'car' | 'moto'; name: string; start: number; end: number; dur: number; moving: number; dist: number
  avg: number; avgMoving: number; max: number; elevGain: number; stops: number; poly: [number, number][]
  bbox: [number, number, number, number]; route: string | null; carplay: boolean
}
type Route = { id: string; name: string; start: [number, number]; end: [number, number]; dist: number; rides: string[] }
type Live = { id: string; mode: string; created: number; last: number; stopped: number; to: string[]; call?: string; trail: [number, number, number, number][]; dist: number; dur: number; speed: number }

let DIR = '', RIDES = '', event: (src: string, text: string, level?: string) => void = () => {}
let index: Summary[] = [], routes: Route[] = [], settings: { lastTo: string[] } = { lastTo: [] }
const lives = new Map<string, Live>()

const readJSON = (f: string, d: any) => { try { return JSON.parse(readFileSync(f, 'utf8')) } catch { return d } }
const writeJSON = (f: string, v: any) => { const t = f + '.tmp'; writeFileSync(t, JSON.stringify(v)); renameSync(t, f) }
const saveIndex = () => writeJSON(join(RIDES, 'index.json'), index)
const saveRoutes = () => writeJSON(join(RIDES, 'routes.json'), routes)
const saveSettings = () => writeJSON(join(RIDES, 'settings.json'), settings)
const saveLives = () => writeJSON(join(RIDES, 'live.json'), [...lives.values()])

export function init(dataDir: string, ev: typeof event) {
  DIR = dataDir; RIDES = join(DIR, 'rides'); event = ev
  mkdirSync(RIDES, { recursive: true })
  index = readJSON(join(RIDES, 'index.json'), [])
  routes = readJSON(join(RIDES, 'routes.json'), [])
  settings = { lastTo: [], ...readJSON(join(RIDES, 'settings.json'), {}) }
  for (const l of readJSON(join(RIDES, 'live.json'), []) as Live[]) lives.set(l.id, l)
  setInterval(expireLives, 60_000)
}

// ── geometry ────────────────────────────────────────────────────────────────
const R = 6371008.8, rad = Math.PI / 180
export function hav(a: number, b: number, c: number, d: number) {
  const dLat = (c - a) * rad, dLon = (d - b) * rad
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a * rad) * Math.cos(c * rad) * Math.sin(dLon / 2) ** 2
  return 2 * R * Math.asin(Math.min(1, Math.sqrt(h)))
}
/** Douglas–Peucker on a local flat projection; keeps ends. */
function simplify(pts: [number, number][], tolM: number): [number, number][] {
  if (pts.length < 3) return pts
  const lat0 = pts[0][0] * rad, kx = R * rad * Math.cos(lat0), ky = R * rad
  const xy = pts.map(p => [p[1] * kx, p[0] * ky])
  const keep = new Uint8Array(pts.length); keep[0] = keep[pts.length - 1] = 1
  const stack: [number, number][] = [[0, pts.length - 1]]
  while (stack.length) {
    const [a, b] = stack.pop()!
    const [x1, y1] = xy[a], [x2, y2] = xy[b], dx = x2 - x1, dy = y2 - y1, L = dx * dx + dy * dy
    let far = -1, fd = 0
    for (let i = a + 1; i < b; i++) {
      const [x, y] = xy[i]
      let t = L ? ((x - x1) * dx + (y - y1) * dy) / L : 0; t = Math.max(0, Math.min(1, t))
      const d = Math.hypot(x - (x1 + t * dx), y - (y1 + t * dy))
      if (d > fd) { fd = d; far = i }
    }
    if (fd > tolM && far > 0) { keep[far] = 1; stack.push([a, far], [far, b]) }
  }
  return pts.filter((_, i) => keep[i])
}
function polyFor(pts: [number, number][], target = 150): [number, number][] {
  let tol = 5, out = simplify(pts, tol)
  while (out.length > target && tol < 2000) { tol *= 1.6; out = simplify(pts, tol) }
  return out.map(([a, b]) => [+a.toFixed(5), +b.toFixed(5)])
}

// ── ride analysis ───────────────────────────────────────────────────────────
function clean(raw: any[]): Pt[] {
  const out: Pt[] = []
  for (const r of Array.isArray(raw) ? raw : []) {
    if (!Array.isArray(r) || r.length < 3) continue
    const [t, lat, lon, alt = 0, spd = -1, acc = 0] = r.map(Number)
    if (!isFinite(t) || !isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) continue
    if (acc && acc > 60) continue
    const prev = out[out.length - 1]
    if (prev && t <= prev[0]) continue
    if (prev) {   // drop GPS jumps faster than 90 m/s (~320 km/h)
      const d = hav(prev[1], prev[2], lat, lon), dt = (t - prev[0]) / 1000
      if (dt > 0 && d / dt > 90) continue
    }
    out.push([t, lat, lon, isFinite(alt) ? alt : 0, isFinite(spd) ? spd : -1, acc])
  }
  return out
}
function analyse(id: string, mode: Summary['mode'], name: string, carplay: boolean, pts: Pt[]) {
  let dist = 0, moving = 0, max = 0, gain = 0, stops = 0, stillFor = 0, inStop = false, altRef = pts[0]?.[3] ?? 0
  const cum: number[] = [0]
  for (let i = 1; i < pts.length; i++) {
    const a = pts[i - 1], b = pts[i], d = hav(a[1], a[2], b[1], b[2]), dt = (b[0] - a[0]) / 1000
    dist += d; cum.push(dist)
    const v = b[4] >= 0 ? b[4] : dt > 0 ? d / dt : 0
    if (v > max && v < 90) max = v
    if (v >= 1.0 && dt < 30) { moving += dt; stillFor = 0; inStop = false }
    else { stillFor += dt; if (stillFor >= 60 && !inStop) { stops++; inStop = true } }
    if (b[3] - altRef > 3) { gain += b[3] - altRef; altRef = b[3] } else if (b[3] < altRef) altRef = b[3]   // 3 m hysteresis against GPS noise
  }
  const start = pts[0]?.[0] ?? Date.now(), end = pts.at(-1)?.[0] ?? start, dur = Math.max(0, (end - start) / 1000)
  const ll = pts.map(p => [p[1], p[2]] as [number, number])
  const lats = ll.map(p => p[0]), lons = ll.map(p => p[1])
  const s: Summary = {
    id, mode, name, start, end, dur: Math.round(dur), moving: Math.round(moving), dist: Math.round(dist),
    avg: dur ? +(dist / dur).toFixed(2) : 0, avgMoving: moving ? +(dist / moving).toFixed(2) : 0, max: +max.toFixed(2),
    elevGain: Math.round(gain), stops, poly: polyFor(ll),
    bbox: ll.length ? [Math.min(...lats), Math.min(...lons), Math.max(...lats), Math.max(...lons)] : [0, 0, 0, 0],
    route: null, carplay,
  }
  return { s, cum }
}

// ── repeated routes ─────────────────────────────────────────────────────────
const MATCH_M = 300
function matchRoute(s: Summary): Route | null {
  const a = s.poly[0], b = s.poly.at(-1); if (!a || !b || s.dist < 500) return null
  return routes.find(r => hav(r.start[0], r.start[1], a[0], a[1]) < MATCH_M && hav(r.end[0], r.end[1], b[0], b[1]) < MATCH_M
    && Math.abs(r.dist - s.dist) / Math.max(r.dist, s.dist) < 0.2) ?? null
}
/** Group a ride with the same trip done before (or a ride that becomes a route once it has a twin). */
function assignRoute(s: Summary) {
  let r = matchRoute(s)
  if (!r) {
    const twin = index.find(o => o.id !== s.id && !o.route && o.dist > 500 && o.poly.length && s.poly.length
      && hav(o.poly[0][0], o.poly[0][1], s.poly[0][0], s.poly[0][1]) < MATCH_M
      && hav(o.poly.at(-1)![0], o.poly.at(-1)![1], s.poly.at(-1)![0], s.poly.at(-1)![1]) < MATCH_M
      && Math.abs(o.dist - s.dist) / Math.max(o.dist, s.dist) < 0.2)
    if (!twin) return null
    r = { id: randomBytes(6).toString('hex'), name: `Ruta ${routes.length + 1}`, start: twin.poly[0], end: twin.poly.at(-1)!, dist: twin.dist, rides: [twin.id] }
    twin.route = r.id; routes.push(r)
  }
  if (!r.rides.includes(s.id)) r.rides.push(s.id)
  s.route = r.id
  const members = index.filter(o => r!.rides.includes(o.id)).concat(index.some(o => o.id === s.id) ? [] : [s])
  r.dist = Math.round(members.reduce((n, o) => n + o.dist, 0) / members.length)
  return r
}
function compareFor(s: Summary) {
  if (!s.route) return null
  const r = routes.find(x => x.id === s.route); if (!r) return null
  const durs = index.filter(o => r.rides.includes(o.id)).map(o => o.dur).sort((a, b) => a - b)
  if (durs.length < 2) return null
  return { route: r.id, routeName: r.name, times: durs.length, best: durs[0], avg: Math.round(durs.reduce((a, b) => a + b, 0) / durs.length), rank: durs.indexOf(s.dur) + 1, deltaBest: s.dur - durs[0] }
}

// ── saving ──────────────────────────────────────────────────────────────────
const safeId = (v: any) => String(v || '').replace(/[^A-Za-z0-9-]/g, '').slice(0, 64)
function rideFile(id: string) { return join(RIDES, safeId(id) + '.json') }
function saveRide(body: any) {
  const id = safeId(body.id) || randomBytes(8).toString('hex')
  const mode: Summary['mode'] = body.mode === 'car' ? 'car' : 'moto'
  const pts = clean(body.points)
  if (pts.length < 2) throw new Error('La ruta no tiene puntos suficientes')
  const old = index.find(o => o.id === id)
  if (old?.route) { const r = routes.find(x => x.id === old.route); if (r) r.rides = r.rides.filter(x => x !== id) }
  index = index.filter(o => o.id !== id)
  const { s } = analyse(id, mode, String(body.name || old?.name || '').slice(0, 60), !!body.carplay, pts)
  if (!s.name) s.name = defaultName(s)
  writeJSON(rideFile(id), { id, points: pts.map(p => [p[0], +p[1].toFixed(6), +p[2].toFixed(6), Math.round(p[3] * 10) / 10, Math.round(p[4] * 100) / 100]) })
  assignRoute(s)
  index.push(s); index.sort((a, b) => b.start - a.start)
  routes = routes.filter(r => r.rides.length > 0)
  saveIndex(); saveRoutes()
  event('Rutas', `${s.mode === 'car' ? '🚗' : '🏍'} ${(s.dist / 1000).toFixed(1)} km en ${fmtDur(s.dur)} guardada`)
  return s
}
function defaultName(s: Summary) {
  const h = new Date(s.start).getHours(), part = h < 6 ? 'de madrugada' : h < 13 ? 'de mañana' : h < 20 ? 'de tarde' : 'de noche'
  return `${s.mode === 'car' ? 'Coche' : 'Moto'} ${part}`
}
const fmtDur = (s: number) => s >= 3600 ? `${Math.floor(s / 3600)} h ${Math.round(s % 3600 / 60)} min` : `${Math.round(s / 60)} min`
function loadPoints(id: string): number[][] { return readJSON(rideFile(id), { points: [] }).points }

// ── stats ───────────────────────────────────────────────────────────────────
function periodStart(period: string, now = new Date()) {
  const d = new Date(now); d.setHours(0, 0, 0, 0)
  if (period === 'week') { d.setDate(d.getDate() - ((d.getDay() + 6) % 7)); return +d }
  if (period === 'month') { d.setDate(1); return +d }
  if (period === 'year') { d.setMonth(0, 1); return +d }
  return 0
}
function total(list: Summary[]) { return { n: list.length, dist: list.reduce((a, s) => a + s.dist, 0), dur: list.reduce((a, s) => a + s.dur, 0), moving: list.reduce((a, s) => a + s.moving, 0), max: list.reduce((a, s) => Math.max(a, s.max), 0) } }
function stats(period: string) {
  const from = periodStart(period), list = index.filter(s => s.start >= from)
  // buckets: days of the week / days of the month / months of the year / last 12 months for "all"
  const buckets: { label: string; start: number; car: number; moto: number }[] = []
  const now = new Date()
  if (period === 'week') for (let i = 0; i < 7; i++) { const d = new Date(from); d.setDate(d.getDate() + i); buckets.push({ label: d.toLocaleDateString('es-ES', { weekday: 'short' }), start: +d, car: 0, moto: 0 }) }
  else if (period === 'month') { const n = new Date(now.getFullYear(), now.getMonth() + 1, 0).getDate(); for (let i = 1; i <= n; i++) buckets.push({ label: String(i), start: +new Date(now.getFullYear(), now.getMonth(), i), car: 0, moto: 0 }) }
  else if (period === 'year') for (let m = 0; m < 12; m++) buckets.push({ label: new Date(now.getFullYear(), m, 1).toLocaleDateString('es-ES', { month: 'short' }), start: +new Date(now.getFullYear(), m, 1), car: 0, moto: 0 })
  else for (let k = 11; k >= 0; k--) { const d = new Date(now.getFullYear(), now.getMonth() - k, 1); buckets.push({ label: d.toLocaleDateString('es-ES', { month: 'short' }), start: +d, car: 0, moto: 0 }) }
  const src = period === 'all' ? index.filter(s => s.start >= buckets[0].start) : list
  for (const s of src) { let b = buckets.findLast(x => x.start <= s.start); if (b) b[s.mode] += s.dist }
  const by = (k: keyof Summary) => list.slice().sort((a, b) => (b[k] as number) - (a[k] as number))[0] ?? null
  return {
    period, totals: { all: total(list), car: total(list.filter(s => s.mode === 'car')), moto: total(list.filter(s => s.mode === 'moto')) },
    buckets, longest: by('dist'), fastest: by('max'),
    records: { allTimeDist: index.reduce((a, s) => a + s.dist, 0), allTimeRides: index.length, longestEver: index.slice().sort((a, b) => b.dist - a.dist)[0] ?? null, topSpeedEver: index.slice().sort((a, b) => b.max - a.max)[0] ?? null },
  }
}
function routeList() {
  return routes.map(r => {
    const members = index.filter(s => r.rides.includes(s.id)).sort((a, b) => a.dur - b.dur)
    const best = members[0]
    let bestProfile: [number, number][] = []
    if (best) {
      const pts = loadPoints(best.id), t0 = pts[0]?.[0] ?? 0; let d = 0, lastT = -999
      for (let i = 0; i < pts.length; i++) {
        if (i) d += hav(pts[i - 1][1], pts[i - 1][2], pts[i][1], pts[i][2])
        const t = (pts[i][0] - t0) / 1000
        if (t - lastT >= 15 || i === pts.length - 1) { bestProfile.push([Math.round(t), Math.round(d)]); lastT = t }
      }
    }
    return { id: r.id, name: r.name, times: members.length, best: best?.dur ?? 0, avg: members.length ? Math.round(members.reduce((a, s) => a + s.dur, 0) / members.length) : 0, dist: r.dist, start: r.start, end: r.end, bestRide: best?.id ?? null, bestProfile }
  }).filter(r => r.times > 0).sort((a, b) => b.times - a.times)
}
function gpx(s: Summary) {
  const pts = loadPoints(s.id), x = (v: string) => v.replace(/[<&>"]/g, c => ({ '<': '&lt;', '&': '&amp;', '>': '&gt;', '"': '&quot;' } as any)[c])
  return `<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1" creator="ATRIO" xmlns="http://www.topografix.com/GPX/1/1">\n<metadata><name>${x(s.name)}</name><time>${new Date(s.start).toISOString()}</time></metadata>\n<trk><name>${x(s.name)}</name><type>${s.mode === 'car' ? 'driving' : 'motorcycling'}</type><trkseg>\n` +
    pts.map(p => `<trkpt lat="${p[1]}" lon="${p[2]}"><ele>${p[3]}</ele><time>${new Date(p[0]).toISOString()}</time></trkpt>`).join('\n') + `\n</trkseg></trk>\n</gpx>\n`
}

// ── live location links ─────────────────────────────────────────────────────
const LIVE_IDLE = 20 * 60_000, LIVE_MAX = 16 * 3600_000
function expireLives() {
  const now = Date.now(); let changed = false
  for (const l of lives.values()) {
    if (!l.stopped && (now - l.last > LIVE_IDLE || now - l.created > LIVE_MAX)) { l.stopped = now; l.trail = []; changed = true; event('Rutas', 'enlace de ubicación en directo caducado') }
    if (l.stopped && now - l.stopped > 7 * 86400_000) { lives.delete(l.id); changed = true }
  }
  if (changed) saveLives()
}
async function jarvis(path: string, body?: any) {
  const r = await fetch('http://127.0.0.1:3000' + path, { method: body ? 'POST' : 'GET', headers: { 'content-type': 'application/json' }, body: body ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(20_000) })
  return r.json()
}
const PUBLIC = () => (process.env.VC_PUBLIC_URL || 'https://origen.example.com').replace(/\/+$/, '')
async function liveStart(body: any) {
  const id = randomBytes(16).toString('hex'), mode = body.mode === 'car' ? 'car' : 'moto', now = Date.now()
  const to = (Array.isArray(body.to) ? body.to : []).map(String).filter((j: string) => /^[\w.:-]+@[\w.]+$/.test(j)).slice(0, 15)
  const l: Live = { id, mode, created: now, last: now, stopped: 0, to: [], trail: [], dist: 0, dur: 0, speed: 0 }
  // "Llamar" button on the public page: on unless the phone sends call:false. Your own WhatsApp number, from JARVIS.
  if (body.call !== false) { try { const me = String((await jarvis('/api/widgets/whatsapp')).me || '').replace(/\D/g, ''); if (me.length >= 8) l.call = me } catch {} }
  lives.set(id, l); saveLives()
  const url = `${PUBLIC()}/live/${id}`
  // The phone shares the link itself (WhatsApp's own chat picker or the iOS share sheet). Nothing is sent from the
  // user's WhatsApp account through JARVIS, so the account can't get flagged for automated messages.
  if (to.length) { settings.lastTo = []; saveSettings() }
  event('Rutas', 'ubicación en directo: enlace creado (lo compartes tú)')
  return { id, url, sent: [], whatsapp: 'lo compartes tú' }
}
function livePoint(id: string, body: any) {
  const l = lives.get(id); if (!l) throw new Error('Ese enlace no existe')
  if (l.stopped) return { ok: false, stopped: true }
  for (const p of (Array.isArray(body.points) ? body.points : []).slice(-600)) {
    const [t, lat, lon, spd] = (Array.isArray(p) ? p : []).map(Number)
    if (!isFinite(t) || !isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 90 || Math.abs(lon) > 180) continue
    const prev = l.trail.at(-1); if (prev && t <= prev[0]) continue
    l.trail.push([t, +lat.toFixed(5), +lon.toFixed(5), isFinite(spd) ? +spd.toFixed(1) : 0])
  }
  if (l.trail.length > 4000) l.trail = l.trail.filter((_, i) => i % 2 === 0 || i > l.trail.length - 500)
  l.last = Date.now(); l.dist = Math.max(0, +body.dist || l.dist); l.dur = Math.max(0, +body.dur || l.dur); l.speed = l.trail.at(-1)?.[3] ?? 0
  if (Math.random() < 0.2) saveLives()
  return { ok: true }
}
function liveStop(id: string) {
  const l = lives.get(id); if (!l) return { ok: true }
  if (!l.stopped) { l.stopped = Date.now(); l.trail = []; saveLives(); event('Rutas', 'ubicación en directo terminada') }
  return { ok: true }
}

// ── HTTP ────────────────────────────────────────────────────────────────────
const J = (v: any, status = 200) => Response.json(v, { status })
export async function handle(req: Request, url: URL, body: any): Promise<Response | null> {
  const p = url.pathname
  if (!p.startsWith('/api/rides') && !p.startsWith('/api/live/')) return null
  const post = req.method === 'POST'
  try {
    if (p === '/api/rides' && post) { const s = saveRide(body); return J({ ok: true, ride: s, compare: compareFor(s) }) }
    if (p === '/api/rides') {
      const mode = url.searchParams.get('mode'), before = +(url.searchParams.get('before') || 0), limit = Math.min(200, +(url.searchParams.get('limit') || 50) || 50)
      const list = index.filter(s => (!mode || s.mode === mode) && (!before || s.start < before))
      return J({ rides: list.slice(0, limit), total: list.length })
    }
    if (p === '/api/rides/stats') return J(stats(['week', 'month', 'year', 'all'].includes(url.searchParams.get('period')!) ? url.searchParams.get('period')! : 'week'))
    if (p === '/api/rides/routes') return J({ routes: routeList() })
    if (p === '/api/rides/heat') return J({ lines: index.map(s => s.poly) })
    if (p === '/api/rides/contacts') {
      try {
        const q = (url.searchParams.get('q') || '').slice(0, 60)
        const d = await jarvis('/api/widgets/whatsapp/contacts?q=' + encodeURIComponent(q))
        // the people picked last time always come back (so they stay selectable while searching)
        const lastPeople = q ? [] : settings.lastTo.map(j => d.contacts?.find((c: any) => c.jid === j)).filter(Boolean)
        const recent = [...lastPeople, ...(d.contacts || []).filter((c: any) => !settings.lastTo.includes(c.jid) || q)].slice(0, 40)
        return J({ whatsapp: d.status, q, recent, last: settings.lastTo })
      } catch { return J({ whatsapp: 'JARVIS no responde', recent: [], last: settings.lastTo }) }
    }
    let m = p.match(/^\/api\/rides\/route\/([a-f0-9]{12})\/name$/)
    if (m && post) { const r = routes.find(x => x.id === m![1]); if (!r) return J({ error: 'No existe' }, 404); r.name = String(body.name || r.name).slice(0, 60); saveRoutes(); return J({ ok: true }) }
    m = p.match(/^\/api\/rides\/([A-Za-z0-9-]{1,64})(?:\/(gpx|edit|delete))?$/)
    if (m) {
      const s = index.find(o => o.id === m![1]); if (!s) return J({ error: 'Esa ruta no existe' }, 404)
      if (!m[2] && !post) return J({ ride: s, points: loadPoints(s.id), compare: compareFor(s) })
      if (m[2] === 'gpx') return new Response(gpx(s), { headers: { 'content-type': 'application/gpx+xml; charset=utf-8', 'content-disposition': `attachment; filename="${s.name.replace(/[^\w -]/g, '')}.gpx"` } })
      if (m[2] === 'edit' && post) {
        if (body.name) s.name = String(body.name).slice(0, 60)
        if (body.mode === 'car' || body.mode === 'moto') s.mode = body.mode
        saveIndex(); return J({ ok: true, ride: s })
      }
      if (m[2] === 'delete' && post) {
        index = index.filter(o => o.id !== s.id)
        for (const r of routes) r.rides = r.rides.filter(x => x !== s.id)
        routes = routes.filter(r => r.rides.length > 1)   // a route needs at least two rides
        for (const o of index) if (o.route && !routes.some(r => r.id === o.route)) o.route = null
        try { unlinkSync(rideFile(s.id)) } catch {}
        saveIndex(); saveRoutes(); event('Rutas', 'ruta borrada'); return J({ ok: true })
      }
    }
    if (p === '/api/live/start' && post) return J(await liveStart(body))
    m = p.match(/^\/api\/live\/([a-f0-9]{32})\/(point|stop)$/)
    if (m && post) return J(m[2] === 'point' ? livePoint(m[1], body) : liveStop(m[1]))
    if (p === '/api/live/list') return J({ live: [...lives.values()].filter(l => !l.stopped).map(l => ({ id: l.id, mode: l.mode, created: l.created, last: l.last, to: l.to.length, dist: l.dist })) })
    return J({ error: 'No existe' }, 404)
  } catch (e: any) { return J({ error: e.message || String(e) }, 400) }
}

// ── public live page (no key: reached only through VisionClaude's /live/<id>) ──
export function handlePublic(url: URL): Response | null {
  const m = url.pathname.match(/^\/live\/([a-f0-9]{32})(\/data)?$/)
  if (!m) return null
  const l = lives.get(m[1])
  const headers = { 'cache-control': 'no-store', 'x-robots-tag': 'noindex', 'referrer-policy': 'no-referrer' }
  if (m[2]) {
    if (!l) return Response.json({ state: 'gone' }, { status: 404, headers })
    if (l.stopped) return Response.json({ state: 'ended', ended: l.stopped, dist: l.dist, dur: l.dur }, { headers })
    return Response.json({ state: 'live', mode: l.mode, started: l.created, last: l.last, dist: l.dist, dur: l.dur, speed: l.speed, call: l.call || null, trail: l.trail.slice(-1500).map(p => [p[1], p[2]]), pos: l.trail.at(-1) ?? null }, { headers })
  }
  return new Response(LIVE_HTML, { headers: { ...headers, 'content-type': 'text/html; charset=utf-8' } })
}

const LIVE_HTML = `<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="robots" content="noindex"><title>En ruta · ATRIO</title><meta name="theme-color" content="#0a0403">
<link rel="stylesheet" href="https://unpkg.com/leaflet@1.9.4/dist/leaflet.css" integrity="sha256-p4NxAoJBhIIN+hmNHrzRCf9tD/miZyoHS5obTRR9BMY=" crossorigin="">
<script src="https://unpkg.com/leaflet@1.9.4/dist/leaflet.js" integrity="sha256-20nQCchB9co0qIjJZRGuk2/Z9VM+kNiyxNV1lvTlZBo=" crossorigin=""></script>
<style>
 html,body{margin:0;height:100%;background:#0a0403;color:#ffe6d8;font:15px/1.35 -apple-system,system-ui,Segoe UI,sans-serif}
 #map{position:fixed;inset:0}.tiles{filter:invert(1) hue-rotate(185deg) brightness(.78) contrast(1.15) saturate(.35) sepia(.25)}.leaflet-container{background:#0a0403}
 .card{position:fixed;left:12px;right:12px;bottom:calc(14px + env(safe-area-inset-bottom));z-index:1100;background:rgba(18,8,5,.9);backdrop-filter:blur(16px);-webkit-backdrop-filter:blur(16px);
  border:1px solid rgba(255,122,48,.35);border-radius:22px;padding:14px 18px;box-shadow:0 18px 50px rgba(0,0,0,.55);animation:up .7s cubic-bezier(.2,1.4,.4,1) both}
 @keyframes up{from{transform:translateY(40px);opacity:0}}
 .top{display:flex;align-items:center;gap:10px;font-weight:600;letter-spacing:.04em}
 .dot{width:10px;height:10px;border-radius:50%;background:#39f5a0;box-shadow:0 0 12px #39f5a0;animation:p 1.6s infinite}@keyframes p{50%{opacity:.35;transform:scale(.7)}}
 .dot.off{background:#ff5a3c;box-shadow:0 0 12px #ff5a3c;animation:none}
 .sub{margin-left:auto;font-weight:400;opacity:.6;font-size:.85em}
 .nums{display:grid;grid-template-columns:repeat(3,1fr);gap:8px;margin-top:10px;text-align:center}
 .nums b{display:block;font-size:1.6em;font-weight:300;color:#ff9a5c;font-variant-numeric:tabular-nums}.nums span{font-size:.72em;opacity:.6;letter-spacing:.12em;text-transform:uppercase}
 .me{width:22px;height:22px;border-radius:50%;background:#ff7a30;border:3px solid #fff;box-shadow:0 0 0 6px rgba(255,122,48,.3),0 0 24px #ff7a30}
 .end{position:fixed;inset:0;z-index:600;display:grid;place-items:center;text-align:center;background:#0a0403;font-size:1.2em}
 .end small{display:block;opacity:.6;font-size:.75em;margin-top:8px}
 .acts{display:none;gap:8px;margin-top:12px}.acts.on{display:flex}
 .acts a{flex:1;display:flex;align-items:center;justify-content:center;gap:8px;min-height:46px;border-radius:14px;text-decoration:none;font-weight:600;color:#1a0703;background:linear-gradient(180deg,#ff9a5c,#ff6a2a);box-shadow:0 8px 24px rgba(255,106,42,.35);transition:transform .2s}
 .acts a:active{transform:scale(.96)}.acts a.wa{background:rgba(57,245,160,.14);color:#7dffb8;border:1px solid rgba(57,245,160,.35);box-shadow:none}
 .acts a .ring{display:inline-block;animation:ring 2.4s ease-in-out infinite}@keyframes ring{0%,60%,100%{transform:rotate(0)}65%,75%,85%{transform:rotate(-14deg)}70%,80%,90%{transform:rotate(14deg)}}
</style></head><body><div id="map"></div>
<div class="card" id="card"><div class="top"><span class="dot" id="dot"></span><span id="who">En ruta</span><span class="sub" id="ago">conectando…</span></div>
<div class="nums"><div><b id="spd">–</b><span>km/h</span></div><div><b id="dst">–</b><span>km</span></div><div><b id="tim">–</b><span>tiempo</span></div></div>
<div class="acts" id="acts"><a id="call" href="#"><span class="ring">📞</span>Llamar</a><a id="wa" class="wa" href="#" target="_blank" rel="noopener">💬 WhatsApp</a></div></div>
<script>
const id=location.pathname.split('/').pop();let map,line,me,first=true;
function ini(){map=L.map('map',{zoomControl:false,attributionControl:false});L.control.attribution({position:'topright'}).addTo(map);map.setView([40.4,-3.7],6);
L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png',{maxZoom:19,className:'tiles',attribution:'© <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>'}).addTo(map);
line=L.polyline([],{color:'#ff7a30',weight:5,opacity:.9}).addTo(map);me=L.marker([0,0],{icon:L.divIcon({className:'',html:'<div class="me"></div>',iconSize:[22,22],iconAnchor:[11,11]})});}
const t=s=>{s=Math.round(s);const h=Math.floor(s/3600),m=Math.floor(s%3600/60);return h?h+':'+String(m).padStart(2,'0'):m+' min'};
async function tick(){try{const r=await fetch('/live/'+id+'/data',{cache:'no-store'});const d=await r.json();
if(d.state!=='live'){document.getElementById('acts').classList.remove('on');document.body.insertAdjacentHTML('beforeend','<div class="end"><div>🏁 Ruta terminada<small>'+(d.state==='ended'?'La ubicación ya no se comparte.':'Este enlace no existe o ha caducado.')+'</small></div></div>');return}
document.getElementById('who').textContent=d.mode==='car'?'🚗 En coche':'🏍 En moto';
if(d.call){document.getElementById('call').href='tel:+'+d.call;document.getElementById('wa').href='https://wa.me/'+d.call;document.getElementById('acts').classList.add('on')}else document.getElementById('acts').classList.remove('on');
document.getElementById('spd').textContent=Math.round((d.speed||0)*3.6);document.getElementById('dst').textContent=((d.dist||0)/1000).toFixed(1);
document.getElementById('tim').textContent=t((Date.now()-d.started)/1000);const ago=Math.round((Date.now()-d.last)/1000);
document.getElementById('ago').textContent=ago<15?'en directo':'hace '+(ago<90?ago+' s':Math.round(ago/60)+' min');document.getElementById('dot').className='dot'+(ago>60?' off':'');
if(d.trail.length){line.setLatLngs(d.trail);const p=d.trail[d.trail.length-1];me.setLatLng(p).addTo(map);if(first){map.setView(p,15);first=false}else if(!map.getBounds().pad(-.2).contains(p))map.panTo(p,{animate:true})}
}catch(e){document.getElementById('ago').textContent='sin conexión'}setTimeout(tick,4000)}
ini();tick();
</script></body></html>`
