// ATRIO · full control of the PC from the phone: a real terminal and the live screen with touch/keyboard input.
//
// These are the most powerful things the phone can do, so they need more than the channel token:
//  - a CONTROL KEY, a random secret made on the iPhone and kept there behind Face ID;
//  - each new key must be approved ONCE on the PC itself (a Windows dialog on the desktop shows a code).
// A leaked channel token alone can't open a terminal or move the mouse.
// The key travels in the POST body (never in a URL), so every route here is POST.
import { createHash, randomInt, timingSafeEqual } from 'node:crypto'
import { readFile, writeFile } from 'node:fs/promises'
import { dirname, extname, basename } from 'node:path'
import { homedir } from 'node:os'
import { dlopen, FFIType, ptr } from 'bun:ffi'
import type { Subprocess } from 'bun'

type Key = { id: string; name: string; hash: string; at: number; approved: boolean; code?: string; lastUsed?: number }
let FILE = '', keys: Key[] = []
let event: (src: string, txt: string, lvl?: string) => void = () => {}
let ps: (s: string, ms?: number) => Promise<{ code: number; out: string; err: string }>
let safePath: (p: unknown) => Promise<string>
let ffmpeg = 'ffmpeg'

export async function init(file: string, ev: typeof event, p: typeof ps, safe: typeof safePath, ff: string) {
  FILE = file; event = ev; ps = p; safePath = safe; ffmpeg = ff
  try { keys = JSON.parse(await readFile(FILE, 'utf8')).keys || [] } catch {}
  keys = keys.filter(k => k.approved)   // a pending request doesn't survive a restart
  setInterval(sweep, 5000)
}
const save = () => writeFile(FILE, JSON.stringify({ keys }, null, 1)).catch(() => {})
const sha = (s: string) => createHash('sha256').update(s).digest('hex')

function keyOf(body: any): Key | null {
  const k = String(body?.ck || '')
  if (k.length < 32) return null
  const h = Buffer.from(sha(k), 'hex')
  for (const x of keys) if (x.approved && timingSafeEqual(h, Buffer.from(x.hash, 'hex'))) { x.lastUsed = Date.now(); return x }
  return null
}

// ── approval on the PC ───────────────────────────────────────────────────────
let asking = false
async function askOnPc(k: Key) {
  asking = true
  const name = k.name.replace(/[^\p{L}\p{N} ._-]/gu, '').slice(0, 40) || 'iPhone'
  const msg = `"${name}" pide CONTROL TOTAL de este PC desde el móvil:\nterminal, ratón, teclado y pantalla en directo.\n\nCódigo en el móvil: ${k.code}\n\nSi no lo has pedido tú, pulsa No.\n¿Lo permites?`
  const s = `Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.MessageBox]::Show('${msg.replace(/'/g, "''")}', 'ATRIO · Permitir control', 'YesNo', 'Warning', 'Button2', [System.Windows.Forms.MessageBoxOptions]::DefaultDesktopOnly)`
  try {
    const r = await ps(s, 180_000)
    if (/^Yes/m.test(r.out.trim())) { k.approved = true; delete k.code; event('sistemas', `control desde "${k.name}" aprobado en el PC`, 'warn'); await save() }
    else { keys = keys.filter(x => x !== k); event('sistemas', `control desde "${k.name}" rechazado`, 'warn') }
  } catch { keys = keys.filter(x => x !== k) }
  asking = false
}

// ── terminal ─────────────────────────────────────────────────────────────────
// conhost --headless is Windows' own pseudo-console (what Windows Terminal uses underneath):
// a real interactive console whose screen comes out as VT text, drawn on the phone by xterm.js.
type Term = { id: string; title: string; proc: Subprocess<'pipe', 'pipe', 'pipe'>; buf: string; base: number; started: number; lastRead: number; exited: number | null; waiters: Set<() => void> }
const terms = new Map<string, Term>()
const MAXBUF = 400_000
const RUNNABLE: Record<string, (f: string) => string[]> = {
  '.cmd': f => ['cmd.exe', '/c', f], '.bat': f => ['cmd.exe', '/c', f],
  '.ps1': f => ['powershell.exe', '-NoLogo', '-ExecutionPolicy', 'Bypass', '-File', f],
}
const SHELLS: Record<string, { title: string; cmd: string[] }> = {
  ps: { title: 'PowerShell', cmd: ['powershell.exe', '-NoLogo'] },
  cmd: { title: 'Símbolo del sistema', cmd: ['cmd.exe'] },
  wsl: { title: 'Ubuntu (WSL)', cmd: ['wsl.exe', '--cd', '~'] },
}
export const canRun = (name: string) => extname(name).toLowerCase() in RUNNABLE

async function openTerm(body: any) {
  if (terms.size >= 6) throw new Error('Ya hay 6 terminales abiertas; cierra alguna')
  const cols = Math.max(30, Math.min(200, +body.cols || 60)), rows = Math.max(10, Math.min(80, +body.rows || 30))
  let cmd: string[], title: string, cwd = homedir()
  if (body.file) {
    const f = await safePath(body.file)
    const mk = RUNNABLE[extname(f).toLowerCase()]; if (!mk) throw new Error('Solo se pueden ejecutar .cmd, .bat y .ps1')
    cmd = mk(f); title = basename(f); cwd = dirname(f)
  } else { const s = SHELLS[body.shell] || SHELLS.ps; cmd = s.cmd; title = s.title }
  const proc = Bun.spawn(['conhost.exe', '--headless', '--width', String(cols), '--height', String(rows), '--', ...cmd],
    { cwd, stdin: 'pipe', stdout: 'pipe', stderr: 'pipe', env: { ...process.env, ATRIO_REMOTE: '1' } })
  const t: Term = { id: crypto.randomUUID().slice(0, 8), title, proc, buf: '', base: 0, started: Date.now(), lastRead: Date.now(), exited: null, waiters: new Set() }
  const wake = () => { for (const w of t.waiters) w(); t.waiters.clear() }
  ;(async () => {
    const dec = new TextDecoder()
    try { for await (const c of proc.stdout) { t.buf += dec.decode(c, { stream: true }); if (t.buf.length > MAXBUF) { const cut = t.buf.length - MAXBUF; t.buf = t.buf.slice(cut); t.base += cut } wake() } } catch {}
  })()
  proc.exited.then(code => { t.exited = code ?? 0; wake() })
  terms.set(t.id, t)
  event('sistemas', `terminal "${title}" abierta desde el móvil`, 'warn')
  return { id: t.id, title }
}
async function readTerm(t: Term, from: number) {
  t.lastRead = Date.now()
  const end = () => t.base + t.buf.length
  if (from >= end() && t.exited == null) await new Promise<void>(res => { t.waiters.add(res); setTimeout(res, 20_000) })
  const f = Math.max(from, t.base)
  return { data: t.buf.slice(f - t.base), next: end(), lost: from < t.base, exited: t.exited }
}
async function killTerm(t: Term) {
  try { Bun.spawn(['taskkill.exe', '/PID', String(t.proc.pid), '/T', '/F'], { stdout: 'ignore', stderr: 'ignore' }) } catch {}
  terms.delete(t.id)
}

// ── live screen ──────────────────────────────────────────────────────────────
// ffmpeg's gdigrab records the whole desktop as a stream of JPEGs; the phone polls the newest one.
let ff: Subprocess | null = null, frame: Uint8Array | null = null, fseq = 0, fw = 0, fh = 0, lastFrameReq = 0
const fwait = new Set<() => void>()
function startFF() {
  if (ff) return
  const p = Bun.spawn([ffmpeg, '-hide_banner', '-loglevel', 'error', '-f', 'gdigrab', '-framerate', '8', '-i', 'desktop',
    '-vf', "scale='min(1600,iw)':-2", '-q:v', '7', '-f', 'image2pipe', '-c:v', 'mjpeg', '-'], { stdout: 'pipe', stderr: 'ignore', stdin: 'ignore' })
  ff = p
  event('sistemas', 'pantalla del PC en directo en el móvil', 'warn')
  ;(async () => {
    let acc = new Uint8Array(0)
    try {
      for await (const c of p.stdout as ReadableStream<Uint8Array>) {
        const n = new Uint8Array(acc.length + c.length); n.set(acc); n.set(c, acc.length); acc = n
        for (;;) {
          let s = -1, e = -1
          for (let i = 0; i < acc.length - 1; i++) if (acc[i] === 0xff && acc[i + 1] === 0xd8) { s = i; break }
          if (s < 0) { acc = new Uint8Array(0); break }
          for (let i = s + 2; i < acc.length - 1; i++) if (acc[i] === 0xff && acc[i + 1] === 0xd9) { e = i + 2; break }
          if (e < 0) { if (s > 0) acc = acc.slice(s); break }
          const f = acc.slice(s, e); acc = acc.slice(e)
          for (let i = 2; i < f.length - 9; i++) if (f[i] === 0xff && (f[i + 1] === 0xc0 || f[i + 1] === 0xc2)) { fh = (f[i + 5] << 8) | f[i + 6]; fw = (f[i + 7] << 8) | f[i + 8]; break }
          frame = f; fseq++; for (const w of fwait) w(); fwait.clear()
        }
      }
    } catch {}
    if (ff === p) ff = null
  })()
}
function stopFF() { if (ff) { try { ff.kill() } catch {} ff = null; frame = null } }

// ── mouse & keyboard: Windows' SendInput, called directly (no scripts) ───────────
let U: any = null
function user32() {
  if (!U) U = dlopen('user32.dll', { SendInput: { args: [FFIType.u32, FFIType.ptr, FFIType.i32], returns: FFIType.u32 } }).symbols
  return U
}
const SZ = 40   // sizeof(INPUT) on x64
function send(list: Buffer[]) {
  if (!list.length) return
  const b = Buffer.concat(list)
  user32().SendInput(list.length, ptr(b), SZ)
}
function mouse(flags: number, x?: number, y?: number, data = 0) {
  const b = Buffer.alloc(SZ); b.writeUInt32LE(0, 0)
  if (x != null && y != null) { b.writeInt32LE(Math.round(Math.max(0, Math.min(1, x)) * 65535), 8); b.writeInt32LE(Math.round(Math.max(0, Math.min(1, y)) * 65535), 12); flags |= 0x8000 | 0x4000 | 0x0001 }
  b.writeInt32LE(data, 16); b.writeUInt32LE(flags, 20); return b
}
function kbd(vk: number, scan: number, flags: number) { const b = Buffer.alloc(SZ); b.writeUInt32LE(1, 0); b.writeUInt16LE(vk, 8); b.writeUInt16LE(scan, 10); b.writeUInt32LE(flags, 12); return b }
const VK: Record<string, number> = { enter: 0x0d, backspace: 0x08, tab: 0x09, esc: 0x1b, space: 0x20, pageup: 0x21, pagedown: 0x22, end: 0x23, home: 0x24,
  left: 0x25, up: 0x26, right: 0x27, down: 0x28, delete: 0x2e, insert: 0x2d, win: 0x5b, ctrl: 0x11, alt: 0x12, shift: 0x10, printscreen: 0x2c, menu: 0x5d }
for (let i = 1; i <= 12; i++) VK['f' + i] = 0x6f + i
const EXT = new Set([0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2d, 0x2e, 0x5b, 0x5d])
const BTN: Record<string, [number, number]> = { left: [0x2, 0x4], right: [0x8, 0x10], middle: [0x20, 0x40] }
function input(evs: any[]) {
  const out: Buffer[] = []
  for (const e of evs.slice(0, 200)) {
    const b = BTN[e.b] || BTN.left
    if (e.t === 'move') out.push(mouse(0, e.x, e.y))
    else if (e.t === 'down') out.push(mouse(b[0], e.x, e.y))
    else if (e.t === 'up') out.push(mouse(b[1], e.x, e.y))
    else if (e.t === 'click') { out.push(mouse(0, e.x, e.y)); for (let i = 0; i < Math.min(3, e.n || 1); i++) out.push(mouse(b[0]), mouse(b[1])) }
    else if (e.t === 'scroll') { if (e.dy) out.push(mouse(0x0800, undefined, undefined, Math.round(-e.dy))); if (e.dx) out.push(mouse(0x1000, undefined, undefined, Math.round(e.dx))) }
    else if (e.t === 'text') for (const u of String(e.s || '').slice(0, 2000)) for (const cu of u.split('').map(c => c.charCodeAt(0))) {
      if (cu === 10 || cu === 13) out.push(kbd(0x0d, 0, 0), kbd(0x0d, 0, 2))
      else out.push(kbd(0, cu, 4), kbd(0, cu, 4 | 2))
    }
    else if (e.t === 'key') {
      const k = String(e.k || '').toLowerCase()
      const vk = VK[k] ?? (/^[a-z0-9]$/.test(k) ? k.toUpperCase().charCodeAt(0) : 0); if (!vk) continue
      const mods = (Array.isArray(e.mods) ? e.mods : []).map((m: string) => VK[m]).filter(Boolean)
      for (const m of mods) out.push(kbd(m, 0, EXT.has(m) ? 1 : 0))
      out.push(kbd(vk, 0, EXT.has(vk) ? 1 : 0), kbd(vk, 0, (EXT.has(vk) ? 1 : 0) | 2))
      for (const m of mods.reverse()) out.push(kbd(m, 0, (EXT.has(m) ? 1 : 0) | 2))
    }
  }
  send(out)
}

function sweep() {
  const now = Date.now()
  if (ff && now - lastFrameReq > 15_000) stopFF()
  for (const t of terms.values()) {
    if (t.exited != null && now - t.lastRead > 10 * 60_000) terms.delete(t.id)
    else if (t.exited == null && now - t.lastRead > 45 * 60_000) { event('sistemas', `terminal "${t.title}" cerrada por inactividad`); killTerm(t) }
  }
}

// ── routes ───────────────────────────────────────────────────────────────────
export async function handle(req: Request, url: URL, body: any): Promise<Response | null> {
  const p = url.pathname
  if (!p.startsWith('/api/ctl/')) return null
  const err = (m: string, status = 400) => Response.json({ error: m }, { status })
  if (req.method !== 'POST') return err('Solo POST', 405)
  try {
    if (p === '/api/ctl/enroll') {
      const ck = String(body?.ck || ''); if (ck.length < 32 || ck.length > 200) return err('Clave no válida')
      const h = sha(ck), have = keys.find(k => k.hash === h)
      if (have) return Response.json({ approved: have.approved, code: have.code })
      if (asking) return err('Ya hay una petición esperando en el PC', 409)
      const k: Key = { id: crypto.randomUUID().slice(0, 8), name: String(body.name || 'iPhone').slice(0, 40), hash: h, at: Date.now(), approved: false, code: String(randomInt(100000, 999999)) }
      keys.push(k); askOnPc(k)
      return Response.json({ approved: false, code: k.code })
    }
    if (p === '/api/ctl/state') {
      const ck = String(body?.ck || ''), k = ck ? keys.find(x => x.hash === sha(ck)) : null
      return Response.json({ known: !!k, approved: !!k?.approved, code: k?.code || null })
    }
    const k = keyOf(body); if (!k) return err('Este móvil no tiene permiso de control. Desbloquéalo con Face ID y apruébalo en el PC.', 403)

    if (p === '/api/ctl/revoke') { keys = keys.filter(x => x !== k); await save(); event('sistemas', `control desde "${k.name}" retirado`); return Response.json({ ok: true }) }

    if (p === '/api/ctl/term/open') return Response.json(await openTerm(body))
    if (p === '/api/ctl/term/list') return Response.json({ terms: [...terms.values()].map(t => ({ id: t.id, title: t.title, started: t.started, exited: t.exited })) })
    const t = body.id ? terms.get(String(body.id)) : null
    if (p.startsWith('/api/ctl/term/') && !t) return err('Esa terminal ya no existe', 404)
    if (p === '/api/ctl/term/read') return Response.json(await readTerm(t!, Math.max(0, +body.from || 0)))
    if (p === '/api/ctl/term/write') { if (t!.exited == null) { t!.proc.stdin.write(String(body.data ?? '').slice(0, 20000)); t!.proc.stdin.flush() } return Response.json({ ok: true }) }
    if (p === '/api/ctl/term/close') { await killTerm(t!); return Response.json({ ok: true }) }

    if (p === '/api/ctl/screen/frame') {
      lastFrameReq = Date.now(); startFF()
      const after = +body.after || 0
      if (!frame || fseq <= after) await new Promise<void>(res => { fwait.add(res); setTimeout(res, 3000) })
      if (!frame) return err('La pantalla no arranca (¿ffmpeg?)', 503)
      return new Response(frame, { headers: { 'content-type': 'image/jpeg', 'cache-control': 'no-store', 'content-disposition': `inline; filename="f-${fseq}-${fw}x${fh}.jpg"` } })
    }
    if (p === '/api/ctl/screen/stop') { stopFF(); return Response.json({ ok: true }) }
    if (p === '/api/ctl/input') { input(Array.isArray(body.ev) ? body.ev : []); return Response.json({ ok: true }) }
    return err('No existe', 404)
  } catch (e: any) { return err(e?.message || String(e)) }
}
