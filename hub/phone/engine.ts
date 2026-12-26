// Runs inside the ATRIO pages on the iPhone. Habits, notes, pádel and Latas are answered from the phone itself, with the
// same rules the PC uses, so they work with the PC off. The app keeps the data and the changes still to send (PhoneStore.swift).
// Built into the pages by phone/build.mjs. In a browser, or in an older app without "store", it does nothing.
import { type Life, dayKey, lifeHabit, lifeHistory, lifeName, lifeStep, lifeView } from '../life-core'
import { HOME, OVERPASS, clubsFrom, clubsQuery, clubsView, padelSave, weatherFrom, weatherUrl } from '../padel-core'
import { type Note, noteBody, noteSave } from '../notes-core'
import { type Db, change, view, widget } from '../latas-core'

type Op = { id: string; at: number; path: string; body: any }
type Set1 = 'life' | 'notes' | 'padel' | 'latas'
const W = window as any, R = W.webkit?.messageHandlers?.origenR, on = !!R && (W.ATRIO?.caps || []).includes('store')
const say = (m: any) => Promise.resolve(R.postMessage({ type: 'store', ...m })).catch(() => null)
const json = (x: any, status = 200) => new Response(JSON.stringify(x), { status, headers: { 'content-type': 'application/json' } })
const hex = (n: number) => [...crypto.getRandomValues(new Uint8Array(n / 2))].map(x => x.toString(16).padStart(2, '0')).join('')
const real = (alias: Record<string, string>, id: any) => { let x = String(id ?? ''); for (let i = 0; i < 5 && alias?.[x]; i++) x = alias[x]; return x }

/** What this phone has right now: the last state from the PC with the phone's own changes on top. */
async function load(set: Set1): Promise<{ s: any; ops: Op[]; off: boolean } | null> {
  const r: any = await say({ op: 'load', set }); if (!r?.ok || !r.state) return null
  let s: any, ops: Op[] = []; try { s = JSON.parse(r.state); ops = (r.ops || []).map((o: any) => ({ ...o, body: JSON.parse(o.body) })) } catch { return null }
  for (const o of ops) try { play(set, s, o) } catch {}
  return { s, ops, off: !!r.off }
}
/** One change on top of a state, the same way the PC will do it. */
function play(set: Set1, s: any, o: Op): { error?: string; status?: number; r?: any } {
  const b = o.body
  if (set === 'life') {
    if (o.path === '/life/step') { const r = lifeStep(s as Life, String(b.id), Number(b.delta ?? 1), b.set === undefined ? undefined : Number(b.set), b.day); return r ? { r } : { error: 'no existe', status: 404 } }
    if (o.path === '/life/habit') { const r = lifeHabit(s, b, b.nid, b.day); return { error: r.error, r: r.habit } }
    lifeName(s, b.name); return {}
  }
  if (set === 'padel') { if (o.path === '/padel/clubs') { s.clubs = b.list; s.clubsAt = b.at } else padelSave(s.data, b, b.nid); return {} }
  if (set === 'notes') {
    const id = real(s.alias, b.id)
    if (o.path === '/notes/delete') { s.list = s.list.filter((n: Note) => n.id !== id); return {} }
    return { r: noteSave(s.list, id, b, new Date(o.at).toISOString()) }
  }
  const body = { ...b }; for (const k of ['id', 'drink', 'into']) if (body[k] !== undefined) body[k] = real(s.alias, body[k])
  return change(s.db as Db, o.path.split('/').pop()!, body, b.nid, o.at)
}
async function put(set: Set1, s: any, path: string, body: any, merge = ''): Promise<Response | { r: any; op: Op }> {
  const op: Op = { id: `${Date.now().toString(36)}-${hex(16)}`, at: Date.now(), path, body }, x = play(set, s, op)
  if (x.error) return json({ error: x.error }, x.status || 400)
  const k: any = await say({ op: 'add', set, id: op.id, at: op.at, path, body: JSON.stringify(body), merge })
  if (!k?.ok) return json({ error: 'No se ha podido guardar en el iPhone. Inténtalo otra vez.' }, 500)
  return { r: x.r, op }
}

// photos of cans that are still on the phone: with a barcode it already knows, or a drink picked by hand, they count at once
type Wait = { id: string; at: number; free: boolean; price: number | null; code?: string }
const waiting = async (): Promise<Wait[]> => { const r: any = await Promise.resolve(R.postMessage({ type: 'latas', op: 'state' })).catch(() => null); return r?.pending || [] }
const mk = (w: Wait) => ({ at: w.at, free: w.free, price: w.price ?? null, code: w.code || '' })
function known(db: Db, w: Wait) { return w.code ? db.drinks.find(d => d.codes.includes(w.code!)) : undefined }
let lastSum = ''
function summary(db: Db, wait: Wait[]) {   // for the Home Screen widget, which counts the waiting ones by itself
  const ids = new Set(wait.map(w => w.id)), w = widget({ drinks: db.drinks, entries: db.entries.filter(e => !ids.has(e.id)) }), { at, ...x } = w, t = JSON.stringify(x)
  if (t !== lastSum) { lastSum = t; Promise.resolve(R.postMessage({ type: 'latas', op: 'resumen', ...x })).catch(() => {}) }
}

let asked = 0
/** Asks the app to send and fetch; it calls onStore() if something changed. */
function sync() { if (Date.now() - asked < 2500) return; asked = Date.now(); say({ op: 'sync' }).then((r: any) => { if (r) W.onStore?.({ sets: [], off: !!r.off }) }) }

let finding: Promise<any[]> | null = null
function findClubs() {
  return finding ||= (async () => {
    for (const h of OVERPASS) try { const r = await net(h, { method: 'POST', body: new URLSearchParams({ data: clubsQuery(HOME) }), signal: AbortSignal.timeout(35000) }); if (!r.ok) continue; const l = clubsFrom(await r.json(), HOME); if (l.length) return l } catch {}
    throw new Error('OpenStreetMap no responde ahora mismo')
  })().finally(() => { finding = null })
}
const net = window.fetch.bind(window)   // straight to the internet, without the PC

/** An answer from the phone, or null: then the page asks the PC as always. `keep`: worth keeping as a copy. */
async function answer(key: string, body: any): Promise<{ r: Response; keep?: boolean } | null> {
  const [path, qs] = key.split('?'), q = new URLSearchParams(qs || ''), get = body === undefined, y = (r: any) => ({ r: r instanceof Response ? r : json(r) })
  if (path === '/life' || path.startsWith('/life/')) {
    const d = await load('life'); if (!d) return null
    if (get) { sync(); return path === '/life' ? y(lifeView(d.s)) : path === '/life/history' ? y(lifeHistory(d.s)) : null }
    const day = dayKey(); let x: any
    if (path === '/life/step') x = await put('life', d.s, path, { id: body.id, ...(body.set === undefined ? { delta: Number(body.delta ?? 1) } : { set: Number(body.set) }), day })
    else if (path === '/life/habit') x = await put('life', d.s, path, { ...body, nid: 'h' + Date.now().toString(36), day })
    else if (path === '/life/name') x = await put('life', d.s, path, { name: body.name })
    else return null
    if (x instanceof Response) return y(x)
    const life = lifeView(d.s); return y(path === '/life/step' ? { completed: x.r.completed, uncompleted: x.r.uncompleted, life } : path === '/life/habit' ? { habit: x.r, life } : life)
  }
  if (path === '/notes' || path.startsWith('/notes/')) {
    const d = await load('notes'); if (!d) return null
    if (get) {
      sync(); const old = Date.now() - 8000, wait = new Set(d.ops.filter(o => o.path === '/notes/save' && (d.off || o.at < old)).map(o => real(d.s.alias, o.body.id)))
      return y({ notes: d.s.list.map((n: Note) => wait.has(n.id) ? { ...n, wait: true } : n).sort((a: Note, b: Note) => b.updated.localeCompare(a.updated)) })
    }
    if (path === '/notes/delete') { if (!body.id) return y(json({ error: 'falta la nota' }, 400)); const x = await put('notes', d.s, path, { id: body.id }, 'n:' + real(d.s.alias, body.id)); return y(x instanceof Response ? x : { ok: true }) }
    if (path === '/notes/save') {
      const v = noteBody(body); if (!v.title) return y(json({ error: 'La nota está vacía' }, 400))
      const id = body.id ? real(d.s.alias, body.id) : '', cur = id && d.s.list.find((n: Note) => n.id === id)
      if (!cur && d.s.list.length >= 500) return y(json({ error: 'Hay demasiadas notas (500).' }, 400))
      const sent = d.ops.find(o => o.path === path && real(d.s.alias, o.body.id) === id)   // still the version the PC gave us
      const nid = cur ? id : id || 'p' + hex(10), x = await put('notes', d.s, path, { id: nid, ...v, seen: sent ? sent.body.seen : cur ? cur.updated : '' }, 'n:' + nid)
      return y(x instanceof Response ? x : { note: x.r })
    }
    return null
  }
  if (path === '/padel/weather' && get && !q.has('lat')) {
    try { const r = await net(weatherUrl(HOME), { signal: AbortSignal.timeout(9000) }); const hours = r.ok ? weatherFrom(await r.json()) : []; return hours.length ? { r: json({ hours }), keep: true } : null } catch { return null }
  }
  if (path.startsWith('/padel/')) {
    const d = await load('padel'); if (!d) return null
    if (get && path === '/padel/data') { sync(); return y(d.s.data) }
    if (get && path === '/padel/clubs' && !q.has('lat')) {
      let err = ''
      if (!d.s.clubs.length || q.get('force') === '1' || Date.now() - d.s.clubsAt > 7 * 864e5) {
        const run = findClubs().then(async list => { await put('padel', d.s, path, { list, at: Date.now() }, 'clubs'); return list })
        if (d.s.clubs.length) run.then(() => W.onStore?.({ sets: ['padel'] }), () => {}); else try { await run } catch (e: any) { err = e.message }
      }
      return y({ clubs: clubsView(d.s.data, d.s.clubs, HOME), error: err, loading: false })
    }
    if (!get && path === '/padel/save') {
      const b = { ...body, nid: hex(8) }; if (b.fav !== undefined) b.on = !d.s.data.fav.includes(String(b.fav))
      const x = await put('padel', d.s, path, b); return y(x instanceof Response ? x : { ok: true })
    }
    return null
  }
  if (/^\/latas\/(data|edit|drink|retry|remove)$/.test(path)) {
    const [d, wait] = await Promise.all([load('latas'), waiting()]); if (!d) return null
    const db: Db = d.s.db
    if (get) {
      if (path !== '/latas/data') return null
      sync(); const local: string[] = []
      for (const w of wait) if (!db.entries.some(e => e.id === w.id)) { const k = known(db, w); if (k) { db.entries.push({ id: w.id, ...mk(w), drink: k.id, state: 'ok', tries: 0 } as any); local.push(w.id) } }
      summary(db, wait); return y({ ...view(db), pics: !!d.s.pics, local })
    }
    const b = { ...body, nid: hex(10) }
    if (path === '/latas/edit' && !db.entries.some(e => e.id === real(d.s.alias, b.id))) { const w = wait.find(w => w.id === b.id); if (w) { b.mk = mk(w); if (b.drink === undefined && !b.make) { const k = known(db, w); if (k) b.drink = k.id } } }
    if (path === '/latas/remove' && !db.entries.some(e => e.id === real(d.s.alias, b.id)) && wait.some(w => w.id === b.id)) return y({ ok: true })   // only on the phone: the page then forgets the photo
    const x = await put('latas', d.s, path, b); if (x instanceof Response) return y(x)
    summary(db, wait); return y({ ok: true })
  }
  return null
}
W.PHONE = { on, answer: (key: string, body: any) => on ? answer(key, body).catch((e: any) => { console.error('phone', key, e); return null }) : Promise.resolve(null), check: () => on ? say({ op: 'sync', force: true }) : Promise.resolve(null) }
