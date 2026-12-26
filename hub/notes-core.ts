// Notes on the iPhone: JARVIS owns the list; here only what the phone needs to show its own changes before they reach the PC.
export type Note = { id: string; title: string; text: string; created: string; updated: string; wait?: boolean }
export const noteBody = (b: any) => ({ title: String(b.title ?? '').trim().slice(0, 120), text: String(b.text ?? '').slice(0, 20000) })
export function noteSave(list: Note[], id: string, b: any, at: string): Note {
  const v = noteBody(b), n = list.find(x => x.id === id)
  if (n) { Object.assign(n, v, { updated: at }); return n }
  const m = { id, ...v, created: at, updated: at }; list.push(m); return m
}
