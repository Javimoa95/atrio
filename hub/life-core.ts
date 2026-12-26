// Habits: the rules (no files, no network). The PC hub and the iPhone (hub/phone/engine.ts) use this same file.
export type Habit = { id: string; name: string; icon: string; target: number; unit: string; kind?: 'water'; archived?: boolean; created: string }
export type Life = { name: string; habits: Habit[]; log: Record<string, Record<string, number>> }
export const XP_PER_DONE = 10
export const dayKey = (d = new Date()) => d.toLocaleDateString('sv-SE')  // YYYY-MM-DD in local time
export const addDays = (k: string, n: number) => { const d = new Date(k + 'T12:00:00'); d.setDate(d.getDate() + n); return dayKey(d) }

export function lifeView(life: Life, today = dayKey()) {
  const log = life.log
  const done = (k: string, h: Habit) => (log[k]?.[h.id] ?? 0) >= h.target
  let xp = 0
  for (const day of Object.values(log)) for (const h of life.habits) if ((day[h.id] ?? 0) >= h.target) xp += XP_PER_DONE
  const habits = life.habits.filter(h => !h.archived).map(h => {
    let streak = 0, k = done(today, h) ? today : addDays(today, -1)
    while (done(k, h) && streak < 3650) { streak++; k = addDays(k, -1) }
    let best = 0, run = 0
    const keys = Object.keys(log).sort()
    if (keys.length) for (let d = keys[0]; d <= today; d = addDays(d, 1)) { run = done(d, h) ? run + 1 : 0; if (run > best) best = run }
    const week = Array.from({ length: 7 }, (_, i) => { const d = addDays(today, i - 6); return Math.min(1, (log[d]?.[h.id] ?? 0) / h.target) })
    return { ...h, count: log[today]?.[h.id] ?? 0, done: done(today, h), streak, best, week }
  })
  const level = Math.floor(Math.sqrt(xp / 50)) + 1, from = 50 * (level - 1) ** 2, to = 50 * level ** 2
  const days = Array.from({ length: 7 }, (_, i) => { const d = addDays(today, i - 6); const hs = habits.filter(h => h.created <= d); return { day: d, pct: hs.length ? hs.filter(h => done(d, h)).length / hs.length : 0 } })
  return { name: life.name, today, habits, xp, level, levelFrom: from, levelTo: to, days, doneToday: habits.filter(h => h.done).length }
}
/** The last 400 days, for the Health detail (gym-day counters). */
export function lifeHistory(life: Life, now = Date.now()) {
  const from = dayKey(new Date(now - 400 * 864e5))
  return { habits: life.habits.map(h => ({ id: h.id, name: h.name, icon: h.icon, target: h.target })), log: Object.fromEntries(Object.entries(life.log).filter(([k]) => k >= from)) }
}
export function lifeStep(life: Life, id: string, delta: number, set?: number, day = dayKey()) {
  const h = life.habits.find(x => x.id === id); if (!h) return null
  const log = (life.log[day] ??= {}), before = (log[id] ?? 0) >= h.target
  const n = set ?? (log[id] ?? 0) + delta
  log[id] = Math.max(0, Math.min(h.target * 3, Number.isFinite(n) ? n : 0))
  if (!log[id]) delete log[id]
  const after = (log[id] ?? 0) >= h.target
  return { habit: h, completed: !before && after, uncompleted: before && !after }
}
export function lifeHabit(life: Life, body: any, newId: string, day = dayKey()): { habit?: Habit; error?: string } {
  const name = String(body.name ?? '').trim().slice(0, 40)
  let h = life.habits.find(x => x.id === body.id)
  if (body.archived !== undefined && h) h.archived = !!body.archived
  else {
    if (!name) return { error: 'falta el nombre' }
    const fields = { name, icon: String(body.icon || '✦').slice(0, 4), target: Math.max(1, Math.min(50, Math.round(Number(body.target) || 1))), unit: String(body.unit ?? '').slice(0, 16) }
    if (h) Object.assign(h, fields)
    else { h = { id: newId, created: day, ...fields } as Habit; life.habits.push(h) }
  }
  return { habit: h }
}
export const lifeName = (life: Life, name: any) => { life.name = String(name ?? '').trim().slice(0, 30) }
