// Pádel: the rules (no files). The PC hub and the iPhone (hub/phone/engine.ts) use this same file.
export type Padel = { matches: any[]; fav: string[]; clubs: any[] }
export type At = { lat: number; lon: number }
export const HOME: At = { lat: 40.4168, lon: -3.7038 }   // Madrid
export const dist = (a: At, b: At) => { const R = 6371, dLa = (b.lat - a.lat) * Math.PI / 180, dLo = (b.lon - a.lon) * Math.PI / 180; const x = Math.sin(dLa / 2) ** 2 + Math.cos(a.lat * Math.PI / 180) * Math.cos(b.lat * Math.PI / 180) * Math.sin(dLo / 2) ** 2; return 2 * R * Math.asin(Math.sqrt(x)) }
export const km = (a: At, b: At) => Math.round(dist(a, b) * 10) / 10

export const OVERPASS = ['https://overpass-api.de/api/interpreter', 'https://overpass.private.coffee/api/interpreter', 'https://maps.mail.ru/osm/tools/overpass/api/interpreter', 'https://overpass.kumi.systems/api/interpreter']
export const clubsQuery = (at: At) => `[out:json][timeout:30];nwr["sport"~"padel"](around:25000,${at.lat},${at.lon});out center tags 300;`
export function clubsFrom(d: any, at: At) {
  const groups: Record<string, any> = {}
  for (const e of d.elements || []) {
    const t = e.tags || {}, lat = e.lat ?? e.center?.lat, lon = e.lon ?? e.center?.lon; if (lat == null) continue
    const name = t.name || t.operator || ''
    const g = Object.values(groups).find((x: any) => (name && x.name === name) || dist(x, { lat, lon }) < 0.12) as any
    if (g) { g.courts += t.leisure === 'pitch' ? 1 : 0; g.name ||= name; g.web ||= t.website || t['contact:website']; g.phone ||= t.phone || t['contact:phone']; if (t.covered === 'yes' || t.indoor === 'yes') g.indoor = true; continue }
    groups[e.type + e.id] = { id: e.type + e.id, name, lat, lon, courts: t.leisure === 'pitch' ? 1 : 0, web: t.website || t['contact:website'], phone: t.phone || t['contact:phone'], indoor: t.covered === 'yes' || t.indoor === 'yes', town: t['addr:city'] || '', street: t['addr:street'] || '' }
  }
  return Object.values(groups).filter((g: any) => g.name).map((g: any) => ({ ...g, km: km(at, g) })).sort((a: any, b: any) => a.km - b.km).slice(0, 60)
}
export const clubsView = (d: Partial<Padel>, list: any[], at: At) => { const fav = new Set(d.fav || []); return [...(d.clubs || []).map((c: any) => ({ ...c, km: km(at, c), mine: true })), ...list].map(c => ({ ...c, fav: fav.has(c.id) })) }

export const weatherUrl = (at: At) => `https://api.open-meteo.com/v1/forecast?latitude=${at.lat}&longitude=${at.lon}&hourly=temperature_2m,precipitation_probability,wind_speed_10m,weather_code,is_day&forecast_days=4&timezone=Europe%2FMadrid`
export function weatherFrom(j: any) {
  const h = j?.hourly || {}
  return (h.time || []).map((t: string, i: number) => ({ t, temp: h.temperature_2m[i], rain: h.precipitation_probability[i], wind: h.wind_speed_10m[i], code: h.weather_code[i], day: h.is_day[i] }))
}

/** newId: 8 hex characters. */
export function padelSave(d: Padel, body: any, newId: string) {
  d.matches ||= []; d.fav ||= []; d.clubs ||= []
  if (body.match) {
    const m = body.match, rec: any = { id: String(m.id || newId), date: String(m.date || '').slice(0, 16), club: String(m.club || '').slice(0, 60), partner: String(m.partner || '').slice(0, 40), rivals: String(m.rivals || '').slice(0, 80),
      sets: (m.sets || []).slice(0, 5).map((s: any) => [Math.max(0, Math.min(99, +s[0] || 0)), Math.max(0, Math.min(99, +s[1] || 0))]), win: m.win === undefined ? null : !!m.win, level: m.level ? String(m.level).slice(0, 10) : '', note: String(m.note || '').slice(0, 200) }
    if (rec.win === null && rec.sets.length) rec.win = rec.sets.filter((s: number[]) => s[0] > s[1]).length > rec.sets.filter((s: number[]) => s[1] > s[0]).length
    d.matches = [rec, ...d.matches.filter((x: any) => x.id !== rec.id)].sort((a: any, b: any) => b.date.localeCompare(a.date))
  }
  if (body.removeMatch) d.matches = d.matches.filter((x: any) => x.id !== body.removeMatch)
  if (body.fav !== undefined) { const id = String(body.fav), on = body.on ?? !d.fav.includes(id); d.fav = d.fav.filter((x: string) => x !== id); if (on) d.fav.push(id) }   // on: from the phone's queue, where a plain switch could end up the wrong way round
  if (body.club) d.clubs = [...d.clubs.filter((c: any) => c.id !== body.club.id), { id: String(body.club.id || 'mine-' + newId.slice(0, 6)), name: String(body.club.name || '').slice(0, 60), lat: +body.club.lat || HOME.lat, lon: +body.club.lon || HOME.lon, web: String(body.club.web || '').slice(0, 200), phone: String(body.club.phone || '').slice(0, 30), town: String(body.club.town || '').slice(0, 40), courts: +body.club.courts || 0 }]
  if (body.removeClub) d.clubs = d.clubs.filter((c: any) => c.id !== body.removeClub)
  return d
}
