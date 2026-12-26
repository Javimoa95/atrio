// Atrio on the iPhone keeps its own habits, notes, pádel and Latas, and works with this PC off. Here is the other half:
//
//   POST /api/local/sync  { sets: { life: { hash, ops: [{ id, at, path, body }] }, notes: …, padel: …, latas: … } }
//     → { sets: { life: { done: [ids], bad: [{ id, error }], hash, state? } } }
//
//  - every change has its own id and is applied once, however many times it is sent (a lost answer, a retry…)
//  - the answer is the whole state after them (as text), left out when the phone already has that one
//  - things made on the phone may get another id here (a note's, a drink's): `alias` remembers which is which
//  - a note changed in both places keeps both texts
//  - before the first change of each day, a dated copy of everything is kept in data/telefono (the last 14)
import { appendFileSync, existsSync, mkdirSync, readFileSync, readdirSync, renameSync, unlinkSync, writeFileSync } from 'node:fs'
import { createHash, randomBytes } from 'node:crypto'
import { join } from 'node:path'
import { addDays, dayKey } from './life-core'
import { type Note, noteBody } from './notes-core'

type Op = { id: string; at: number; path: string; body: any }
type Deps = {
  life: { state: () => any; step: (id: string, delta: number, set?: number, day?: string) => any; habit: (b: any, id: string, day?: string) => string | undefined; name: (n: any) => void }
  latas: { state: () => any; apply: (what: string, body: any, id?: string, at?: number) => { error?: string; status?: number; drink?: string } }
  padel: { state: () => any; save: (b: any, id: string) => void; clubs: (list: any[], at: number) => void }
  notes: string
}
const SETS = ['life', 'notes', 'padel', 'latas'] as const
let DIR = '', D: Deps, event: (s: string, t: string, l?: string) => void = () => {}
let mem: { done: string[]; alias: Record<string, string>; mine: Record<string, string> } = { done: [], alias: {}, mine: {} }, done = new Set<string>(), broken = false

export function init(dataDir: string, ev: typeof event, deps: Deps) {
  DIR = join(dataDir, 'telefono'); event = ev; D = deps; mkdirSync(DIR, { recursive: true }); broken = false; mem = { done: [], alias: {}, mine: {} }
  const f = join(DIR, 'sync.json')
  if (existsSync(f)) try { const j = JSON.parse(readFileSync(f, 'utf8')); mem = { done: j.done || [], alias: j.alias || {}, mine: j.mine || {} } } catch { broken = true; event('hub', 'iPhone: no puedo leer telefono/sync.json; no aplico cambios', 'err') }
  done = new Set(mem.done)
}
function save() {
  const last = (o: Record<string, string>, n: number) => { const k = Object.keys(o); return k.length > n * 1.2 ? Object.fromEntries(k.slice(-n).map(x => [x, o[x]])) : o }
  if (mem.done.length > 6000) { mem.done = mem.done.slice(-5000); done = new Set(mem.done) }
  mem.alias = last(mem.alias, 1000); mem.mine = last(mem.mine, 1000)
  const f = join(DIR, 'sync.json'), t = f + '.tmp'; writeFileSync(t, JSON.stringify(mem)); renameSync(t, f)
}
const real = (id: any) => { let x = String(id ?? ''); for (let i = 0; i < 5 && mem.alias[x]; i++) x = mem.alias[x]; return x }

async function jarvis(method: string, path = '', b?: unknown) {
  const r = await fetch(D.notes + path, { method, headers: { 'content-type': 'application/json' }, body: b ? JSON.stringify(b) : undefined, signal: AbortSignal.timeout(6000) })
  return { status: r.status, j: await r.json().catch(() => ({})) as any }
}
async function notes(): Promise<Note[]> { const r = await jarvis('GET'); if (r.status !== 200 || !Array.isArray(r.j.notes)) throw new Error('JARVIS no responde'); return r.j.notes }

/** Throws when it could not be done now (the phone keeps it and tries later); returns a text when it never will be. */
async function apply(set: string, o: Op): Promise<string | void> {
  const b = o.body, p = o.path
  if (set === 'life') {
    const now = dayKey(), day = /^\d{4}-\d{2}-\d{2}$/.test(b.day) && b.day <= addDays(now, 1) && b.day >= addDays(now, -400) ? b.day : now   // a habit marked on Friday counts for Friday
    if (p === '/life/step') return D.life.step(String(b.id), Number(b.delta ?? 1), b.set === undefined ? undefined : Number(b.set), day) ? undefined : 'no existe'
    if (p === '/life/habit') return D.life.habit(b, /^h[a-z0-9]{6,16}$/.test(b.nid) ? b.nid : 'h' + Date.now().toString(36), day)
    if (p === '/life/name') return D.life.name(b.name)
  }
  if (set === 'padel') {
    if (p === '/padel/save') return D.padel.save(b, /^[a-f0-9]{8}$/.test(b.nid) ? b.nid : randomBytes(4).toString('hex'))
    if (p === '/padel/clubs') { if (!Array.isArray(b.list) || !b.list.length || b.list.length > 60 || b.list.some((c: any) => typeof c?.id !== 'string' || typeof c.name !== 'string' || !Number.isFinite(c.lat) || !Number.isFinite(c.lon))) return 'lista de clubs no válida'; return D.padel.clubs(b.list, Math.min(Date.now(), +b.at || 0)) }
  }
  if (set === 'latas') {
    const what = p.match(/^\/latas\/(edit|drink|retry|remove)$/)?.[1]; if (!what) return 'no existe'
    const body = { ...b }; for (const k of ['id', 'drink', 'into']) if (body[k] !== undefined) body[k] = real(body[k])
    const nid = /^[a-f0-9]{10}$/.test(b.nid) ? b.nid : undefined, r = D.latas.apply(what, body, nid, o.at > 1.4e12 && o.at < Date.now() ? o.at : undefined)
    if (what === 'remove' && r.status === 404) return   // already gone: that is what was wanted
    if (nid && r.drink && r.drink !== nid) mem.alias[nid] = r.drink
    return r.error
  }
  if (set === 'notes') {
    const id = real(b.id); if (!/^[\w-]{1,40}$/.test(id)) return 'nota no válida'
    if (p === '/notes/delete') { const r = await jarvis('DELETE', '/' + id); if (r.status !== 200 && r.status !== 404) throw new Error('JARVIS ' + r.status); return }
    if (p === '/notes/save') {
      const v = noteBody(b); if (!v.title) return 'La nota está vacía'
      const cur = (await notes()).find(n => n.id === id)
      if (!cur) { const r = await jarvis('POST', '', v); if (r.status !== 200 || !r.j.note?.id) { if (r.status >= 500 && r.j.error?.includes('demasiadas')) return r.j.error; throw new Error('JARVIS ' + r.status) } mem.alias[id] = r.j.note.id; mem.mine[r.j.note.id] = r.j.note.updated; return }
      if (cur.updated !== b.seen && cur.updated !== mem.mine[id] && (cur.text.trim() !== v.text.trim() || cur.title !== v.title) && cur.text.trim()) {   // also changed here since the phone last looked: nothing is lost
        const r = await jarvis('POST', '', { title: (cur.title.slice(0, 100) + ' (versión del PC)'), text: cur.text }); if (r.status !== 200) throw new Error('JARVIS ' + r.status)
      }
      const r = await jarvis('PUT', '/' + id, v); if (r.status !== 200 || !r.j.note) throw new Error('JARVIS ' + r.status)
      mem.mine[id] = r.j.note.updated; return
    }
  }
  return 'no existe'
}
async function state(set: string): Promise<any> {
  if (set === 'life') return D.life.state()
  if (set === 'padel') return D.padel.state()
  if (set === 'latas') { const s = D.latas.state(); return s && { ...s, alias: mem.alias } }
  return { list: await notes(), alias: mem.alias }
}
async function copy() {
  const f = join(DIR, `copia-${dayKey()}.json`); if (existsSync(f)) return
  const all: any = {}; for (const s of SETS) all[s] = await state(s).catch(() => null)
  writeFileSync(f + '.tmp', JSON.stringify(all)); renameSync(f + '.tmp', f)
  for (const x of readdirSync(DIR).filter(x => /^copia-[\d-]{10}\.json$/.test(x)).sort().slice(0, -14)) unlinkSync(join(DIR, x))
}

let turn: Promise<any> = Promise.resolve()   // one at a time: the same change sent twice at once must not slip in twice
export function sync(body: any): Promise<Response> { const r = turn.then(() => run(body), () => run(body)); turn = r.catch(() => {}); return r }
async function run(body: any): Promise<Response> {
  if (broken) return Response.json({ error: 'El registro de cambios del iPhone está dañado en el PC' }, { status: 500 })
  if (!body?.sets || typeof body.sets !== 'object') return Response.json({ error: 'petición no válida' }, { status: 400 })
  const out: any = {}; let n = 0
  if (SETS.some(s => body.sets[s]?.ops?.length)) await copy()
  for (const set of SETS) {
    const q = body.sets[set]; if (!q) continue
    const r: any = out[set] = { done: [], bad: [] }
    for (const raw of (Array.isArray(q.ops) ? q.ops : []).slice(0, 200)) {
      const id = String(raw?.id || ''); if (!/^[\w-]{8,64}$/.test(id)) { r.bad.push({ id, error: 'cambio no válido' }); continue }
      if (done.has(id)) { r.done.push(id); continue }
      try {
        const o: Op = { id, at: +raw.at || Date.now(), path: String(raw.path), body: typeof raw.body === 'string' ? JSON.parse(raw.body) : raw.body || {} }
        const err = await apply(set, o)
        if (err) { r.bad.push({ id, error: err }); appendFileSync(join(DIR, 'rechazados.jsonl'), JSON.stringify({ set, error: err, ...o }) + '\n') } else { r.done.push(id); n++ }
        done.add(id); mem.done.push(id); save()
      } catch (e: any) { r.later = e?.message || String(e); break }   // the order matters: the rest wait too
    }
    try { const s = await state(set); if (s) { const t = JSON.stringify(s), h = createHash('sha1').update(t).digest('hex').slice(0, 16); r.hash = h; if (h !== q.hash) r.state = t } } catch (e: any) { r.later ||= e?.message || String(e) }
  }
  if (n) event('hub', `iPhone: ${n} ${n === 1 ? 'cambio guardado' : 'cambios guardados'}`)
  return Response.json({ ok: true, sets: out })
}
