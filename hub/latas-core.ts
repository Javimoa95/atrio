// ATRIO · Ocio › Latas: the rules (no files, no network), so they can be tested on their own.
//
//  - A can costs what the user typed. With no price typed it costs that drink's average (of the prices typed),
//    and with none typed yet, the usual shop price found for it (shown with ≈).
//  - A free can costs 0 € and counts as saved money.
//  - Months and days are Spanish time, whatever the PC's clock zone says.
export type Drink = { id: string; brand: string; name: string; ml: number | null; caf: number | null; cafEst?: boolean; sug: number | null; kcal: number | null; color: string; codes: string[]; rating: number; can?: Can | null; canAt?: number; canNo?: string[]; est: number | null; estAt?: number; estSrc?: string; at: number }
/** The picture of the can itself: v changes with every new one (so phones fetch it again), tone is its own colour. */
export type Can = { v: number; tone: string; src: string; by: 'estudio' | 'foto'; credit: string }
export type State = 'cola' | 'mirando' | 'ok' | 'duda' | 'error'
export type Entry = { id: string; at: number; drink: string | null; free: boolean; price: number | null; code: string; state: State; tries: number; err?: string; guess?: Partial<Drink> | null; next?: number }
export type Db = { drinks: Drink[]; entries: Entry[] }

const TZ = 'Europe/Madrid'
const dayFmt = new Intl.DateTimeFormat('en-CA', { timeZone: TZ, year: 'numeric', month: '2-digit', day: '2-digit' })
export const dayOf = (t: number) => dayFmt.format(new Date(t))        // 2026-12-24
export const monthOf = (t: number) => dayOf(t).slice(0, 7)             // 2026-12
export const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100
export const label = (d?: Drink | null) => d ? (d.name.toLowerCase().startsWith(d.brand.toLowerCase()) ? d.name : `${d.brand} ${d.name}`).trim() : ''
const num = (v: any, lo: number, hi: number) => { if (v === null || v === undefined || v === '') return null; const n = typeof v === 'number' ? v : parseFloat(String(v).replace(',', '.')); return Number.isFinite(n) && n >= lo && n <= hi ? n : null }
const txt = (v: any, n: number) => String(v ?? '').replace(/[\u0000-\u001f<>]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, n)
export const cleanPrice = (v: any) => { const n = num(v, 0.01, 50); return n === null ? null : r2(n) }
export const cleanCode = (v: any) => /^\d{8,14}$/.test(String(v ?? '')) ? String(v) : ''

/** Anything that comes from the AI, the food database or a form, made safe and plausible. */
export function cleanDrink(x: any): Pick<Drink, 'brand' | 'name' | 'ml' | 'caf' | 'sug' | 'kcal' | 'color'> | null {
  const brand = txt(x?.brand, 40), name = txt(x?.name, 60)
  if (!name && !brand) return null
  const color = /^#[0-9a-f]{6}$/i.test(String(x?.color || '')) ? String(x.color).toLowerCase() : '#3dff8f'
  return { brand, name: name || brand, ml: num(x?.ml, 30, 2000), caf: num(x?.caf, 0, 1000), sug: num(x?.sug, 0, 300), kcal: num(x?.kcal, 0, 1500), color }
}
/** Open Food Facts gives amounts per 100 ml, sometimes in the wrong unit: only believable ones are used. */
export function fromOff(p: any): any | null {
  if (!p) return null
  const n = p.nutriments || {}, q = String(p.quantity || '').toLowerCase().replace(',', '.')
  const m = q.match(/([\d.]+)\s*(ml|cl|l)\b/); let ml = m ? parseFloat(m[1]) * (m[2] === 'l' ? 1000 : m[2] === 'cl' ? 10 : 1) : null
  if (ml && ml > 2000 && m?.[2] === 'cl') ml = parseFloat(m[1])           // "250cl" on a 250 ml can
  if (!ml || ml < 30 || ml > 2000) ml = null
  const c100 = typeof n.caffeine_100g === 'number' ? n.caffeine_100g * 1000 : null
  const per = (v: any, max: number) => typeof v === 'number' && v >= 0 && v <= max && ml ? Math.round(v * ml / 10) / 10 : null
  const brand = txt(String(p.brands || '').split(',')[0], 40), name = txt(p.product_name_es || p.product_name, 60)
  if (!brand && !name) return null
  return { brand, name, ml, caf: c100 !== null && c100 >= 5 && c100 <= 120 && ml ? Math.round(c100 * ml / 100) : null, sug: per(n.sugars_100g, 30), kcal: per(n['energy-kcal_100g'], 150), energy: (p.categories_tags || []).includes('en:energy-drinks') }
}
/** EU energy drinks are 32 mg of caffeine per 100 ml almost without exception; used only when nothing better is known, and marked. */
export function fillCaffeine(d: { ml: number | null; caf: number | null }) { return d.caf === null && d.ml ? { caf: Math.round(d.ml * 0.32), cafEst: true } : { caf: d.caf, cafEst: false } }

const norm = (s: string) => s.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/\b(energy|energetica|drink|bebida|lata|the|sabor|edition)\b/g, ' ').replace(/[^a-z0-9]+/g, ' ').trim()
export function sameDrink(db: Db, d: { brand: string; name: string; ml: number | null }) {
  const k = norm(label(d as Drink)); if (!k) return null
  return db.drinks.find(x => norm(label(x)) === k && (!x.ml || !d.ml || Math.abs(x.ml - d.ml) < 20)) || null
}

/** A new drink, or the one it turns out to be. newId: 10 hex characters. */
export function addDrink(db: Db, x: any, code: string, newId: string, now = Date.now()): Drink | null {
  const c = cleanDrink(x); if (!c) return null
  const old = sameDrink(db, c)
  if (old) { if (code && !old.codes.includes(code)) old.codes.push(code); for (const k of ['ml', 'sug', 'kcal'] as const) if (old[k] === null) old[k] = c[k]; if (c.caf !== null && (old.caf === null || old.cafEst)) { old.caf = c.caf; old.cafEst = false } return old }
  const d: Drink = { id: newId, ...c, ...fillCaffeine(c), codes: code ? [code] : [], rating: 0, est: null, at: now }
  db.drinks.push(d); return d
}

/** One change by the user. what: edit · drink · retry · remove. newId is used if a drink has to be made. */
export function change(db: Db, what: string, body: any, newId: string, now = Date.now()): { error?: string; status?: number; drink?: string; gone?: string } {
  const E = (error: string, status = 400) => ({ error, status })
  if (what === 'drink') {   // rating, or correcting a drink's details
    const d = db.drinks.find(x => x.id === body.id); if (!d) return E('No existe esa bebida', 404)
    const c = body.brand !== undefined || body.name !== undefined ? cleanDrink({ ...d, ...body }) : null
    if ((body.brand !== undefined || body.name !== undefined) && !c) return E('Escribe un nombre')
    const t = body.into ? db.drinks.find(x => x.id === body.into && x.id !== d.id) : null; if (body.into && !t) return E('No existe esa bebida', 404)
    if (body.rating !== undefined) d.rating = Math.max(0, Math.min(5, Math.round(+body.rating || 0)))
    if (c) { if (label(c as Drink) !== label(d)) { d.can = null; d.canAt = 0; d.canNo = [] } Object.assign(d, { brand: c.brand, name: c.name, ml: c.ml, sug: c.sug, kcal: c.kcal }); if (c.caf !== d.caf) { d.caf = c.caf; d.cafEst = false } }
    if (t) {   // the same drink twice in the list: join them
      for (const e of db.entries) if (e.drink === d.id) e.drink = t.id
      t.codes = [...new Set([...t.codes, ...d.codes])]; t.rating ||= d.rating; t.est ??= d.est; db.drinks = db.drinks.filter(x => x !== d)
    }
    if (body.can === 'otra' && d.can) { d.canNo = [...(d.canNo || []), d.can.src].slice(-20); d.can = null; d.canAt = 0 }   // the picture is wrong: look for another
    return { drink: (t || d).id }
  }
  let e = db.entries.find(x => x.id === body.id)
  if (!e && what === 'edit' && body.mk) {   // chosen on the phone before its photo got here
    if (!/^[a-f0-9-]{8,40}$/.test(String(body.id))) return E('Identificador no válido')
    const m = body.mk, at = +m.at > 1.4e12 && +m.at < now + 864e5 ? Math.round(+m.at) : now
    if (body.drink !== undefined && !db.drinks.some(x => x.id === body.drink)) return E('No existe esa bebida')
    if (body.make && !cleanDrink(body.make)) return E('Escribe la marca o el sabor')
    e = { id: body.id, at, drink: null, free: !!m.free, price: m.free ? null : cleanPrice(m.price), code: cleanCode(m.code), state: 'cola', tries: 0 }; db.entries.push(e)
  }
  if (!e) return E('No existe esa lata', 404)
  if (what === 'edit') {
    // everything is checked first: a change is made whole or not at all
    let price: number | null | undefined; const free = body.free !== undefined ? !!body.free : e.free
    if (body.price !== undefined && !free) { if (body.price === null || body.price === '') price = null; else { price = cleanPrice(body.price); if (price === null) return E('El precio tiene que estar entre 0,01 € y 50 €') } }
    if (body.at !== undefined && !(+body.at > 1.4e12 && +body.at < now + 6e5)) return E('Esa fecha no vale')
    let d: Drink | null | undefined
    if (body.drink !== undefined || body.make) { d = body.make ? addDrink(db, body.make, e.code, newId, now) : db.drinks.find(x => x.id === body.drink); if (!d) return E(body.make ? 'Escribe la marca o el sabor' : 'No existe esa bebida') }
    e.free = free; if (free) e.price = null; else if (price !== undefined) e.price = price
    if (body.at !== undefined) e.at = Math.round(+body.at)
    if (d) {
      const was = e.drink; e.drink = d.id; e.state = 'ok'; e.err = ''; e.guess = null
      if (e.code) { for (const x of db.drinks) if (x !== d) x.codes = x.codes.filter(c => c !== e!.code); if (!d.codes.includes(e.code)) d.codes.push(e.code) }   // it learns from the correction
      if (was && was !== d.id && !db.entries.some(x => x.drink === was)) db.drinks = db.drinks.filter(x => x.id !== was || x.rating > 0)
    }
    return { drink: d?.id }
  }
  if (what === 'retry') { e.state = 'cola'; e.tries = 0; e.next = 0; e.err = ''; return {} }
  if (what === 'remove') {
    db.entries = db.entries.filter(x => x !== e)
    if (e.drink && !db.entries.some(x => x.drink === e!.drink)) db.drinks = db.drinks.filter(x => x.id !== e!.drink || x.rating > 0)
    return { gone: e.id }
  }
  return E('no existe', 404)
}

export function avgPrice(db: Db, id: string): number | null {
  const p = db.entries.filter(e => e.drink === id && !e.free && e.price !== null).map(e => e.price as number)
  return p.length ? r2(p.reduce((a, b) => a + b, 0) / p.length) : null
}
export function usual(db: Db, d?: Drink | null): number | null { return d ? avgPrice(db, d.id) ?? d.est ?? null : null }
export function cost(db: Db, e: Entry, d?: Drink | null): { v: number; est: boolean; unknown: boolean } {
  if (e.free) return { v: 0, est: false, unknown: false }
  if (e.price !== null) return { v: e.price, est: false, unknown: false }
  const u = usual(db, d); return u === null ? { v: 0, est: true, unknown: true } : { v: u, est: true, unknown: false }
}

export function recap(db: Db, entries: Entry[]) {
  const by = new Map(db.drinks.map(d => [d.id, d])), n: Record<string, { n: number; spent: number; last: number }> = {}
  let spent = 0, est = false, unknown = 0, free = 0, saved = 0, caf = 0, sug = 0, ml = 0
  const days: Record<string, number> = {}
  for (const e of entries) {
    const d = e.drink ? by.get(e.drink) : null, c = cost(db, e, d)
    spent += c.v; if (c.est && !c.unknown) est = true; if (c.unknown) unknown++
    if (e.free) { free++; saved += usual(db, d) ?? 0 }
    if (d) { const x = (n[d.id] ||= { n: 0, spent: 0, last: 0 }); x.n++; x.spent += c.v; x.last = Math.max(x.last, e.at); caf += d.caf || 0; sug += d.sug || 0; ml += d.ml || 0 }
    const k = dayOf(e.at); days[k] = (days[k] || 0) + 1
  }
  const top = Object.entries(n).map(([id, x]) => ({ id, n: x.n, spent: r2(x.spent), last: x.last })).sort((a, b) => b.n - a.n || b.last - a.last)
  const best = Object.entries(days).sort((a, b) => b[1] - a[1] || b[0].localeCompare(a[0]))[0]
  const rated = top.map(t => by.get(t.id)!).filter(d => d.rating > 0).sort((a, b) => b.rating - a.rating || (n[b.id].n - n[a.id].n))
  const paid = entries.length - free - unknown
  return { n: entries.length, spent: r2(spent), est, unknown, free, saved: r2(saved), avg: paid > 0 ? r2(spent / paid) : null, variety: top.length, top: top.slice(0, 5), fav: top[0]?.id || null, bestRated: rated[0]?.id || null,
    caf: Math.round(caf), sug: Math.round(sug), ml: Math.round(ml), days: Object.keys(days).length, bestDay: best ? { day: best[0], n: best[1] } : null }
}
export type Recap = ReturnType<typeof recap> & { fresh?: string[]; prevN?: number }

/** Everything the page draws: totals, months, years and today. */
export function view(db: Db, now = Date.now()) {
  const es = db.entries.slice().sort((a, b) => b.at - a.at), today = dayOf(now), month = today.slice(0, 7)
  const months: Record<string, Recap> = {}, years: Record<string, Recap> = {}, first: Record<string, number> = {}
  for (const e of es) if (e.drink) first[e.drink] = Math.min(first[e.drink] ?? Infinity, e.at)
  const group = (len: number, out: Record<string, Recap>) => {
    const g: Record<string, Entry[]> = {}; for (const e of es) (g[dayOf(e.at).slice(0, len)] ||= []).push(e)
    for (const [k, list] of Object.entries(g)) out[k] = { ...recap(db, list), fresh: Object.keys(first).filter(id => dayOf(first[id]).slice(0, len) === k) }
  }
  group(7, months); group(4, years)
  const [y, m] = month.split('-').map(Number), prev = m === 1 ? `${y - 1}-12` : `${y}-${String(m - 1).padStart(2, '0')}`
  for (const k of Object.keys(months)) { const [a, b] = k.split('-').map(Number); months[k].prevN = months[b === 1 ? `${a - 1}-12` : `${a}-${String(b - 1).padStart(2, '0')}`]?.n ?? 0 }
  const cur = months[month] || recap(db, []), day = recap(db, es.filter(e => dayOf(e.at) === today)), all = recap(db, es)
  const count: Record<string, number> = {}; for (const e of es) if (e.drink) count[e.drink] = (count[e.drink] || 0) + 1
  return {
    now, today, month, prev, cur, day: { n: day.n, caf: day.caf, sug: day.sug, kcal: 0 }, all, months, years,
    record: Math.max(0, ...Object.entries(months).filter(([k]) => k !== month).map(([, r]) => r.n)),
    drinks: db.drinks.map(({ canNo, canAt, ...d }) => ({ ...d, label: label(d), n: count[d.id] || 0, avg: avgPrice(db, d.id), usual: usual(db, d) })).sort((a, b) => b.n - a.n || b.at - a.at),
    entries: es.map(e => { const d = db.drinks.find(x => x.id === e.drink), c = cost(db, e, d); return { id: e.id, at: e.at, drink: e.drink, free: e.free, price: e.price, cost: c.unknown ? null : c.v, est: c.est, state: e.state, err: e.err || '', guess: e.guess || null } }),
    working: es.filter(e => e.state === 'cola' || e.state === 'mirando').length,
  }
}
/** The little that the Home Screen widget needs. */
export function widget(db: Db, now = Date.now()) {
  const v = view(db, now), f = v.drinks.find(d => d.id === v.cur.fav)
  return { month: v.month, n: v.cur.n, spent: v.cur.spent, est: v.cur.est, free: v.cur.free, fav: f?.label || '', favN: f ? v.cur.top[0].n : 0, record: v.record, at: now }
}
