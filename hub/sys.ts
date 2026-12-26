// ATRIO · Sistemas hub API: network, PC screen peek, lock, speed test, and the PC file browser.
// Reached from the phone only through VisionClaude's token-checked /app/* allowlist (channel/server.ts).
//
// File browser safety:
//  - only the user folders below (Escritorio, Documentos, Descargas, Imágenes, Vídeos, Música) are reachable;
//  - hidden entries (.env, .git, .ssh, .hub-key…) and secret-looking files are never listed, read or moved;
//  - "Abrir en el PC" only opens documents/media/folders, never programs or scripts;
//  - deleting sends to the Recycle Bin.
import { readdir, stat, rename, mkdir, realpath, readFile, writeFile, unlink } from 'node:fs/promises'
import { existsSync, statSync } from 'node:fs'
import { join, resolve, dirname, basename, extname, sep } from 'node:path'
import { tmpdir, homedir } from 'node:os'

type Run = (cmd: string[], ms?: number) => Promise<{ code: number; out: string; err: string }>
let DATA = '', event: (src: string, txt: string, lvl?: string) => void = () => {}, run: Run, ps: (s: string, ms?: number) => Promise<{ code: number; out: string; err: string }>
let psLaunch: (s: string) => Promise<void>
const q = (s: string) => `'${s.replace(/'/g, "''")}'`

type Dev = { ip: string; mac: string; nick?: string; first: number; last: number }
let st: { devices: Record<string, Dev>; speed?: any; scannedAt?: number; since?: number } = { devices: {} }
const stFile = () => join(DATA, 'sys.json')
async function saveSt() { await writeFile(stFile(), JSON.stringify(st, null, 1)).catch(() => {}) }

export async function init(dataDir: string, ev: typeof event, r: Run, p: typeof ps, pl: typeof psLaunch) {
  DATA = dataDir; event = ev; run = r; ps = p; psLaunch = pl
  try { st = { devices: {}, ...JSON.parse(await readFile(stFile(), 'utf8')) } } catch {}
}

// ── network ──────────────────────────────────────────────────────────────────
const TS = 'C:\\Program Files\\Tailscale\\tailscale.exe'
async function tailscale() {
  if (!existsSync(TS)) return { off: 'Tailscale no está instalado en el PC' }
  const r = await run([TS, 'status', '--json'], 8000)
  try {
    const j = JSON.parse(r.out)
    const map = (p: any, me = false) => ({ name: String(p.DNSName || p.HostName || '').split('.')[0] || p.HostName, os: p.OS, online: me || !!p.Online, ip: p.TailscaleIPs?.[0] || '', lastSeen: p.LastSeen && !p.LastSeen.startsWith('0001') ? Date.parse(p.LastSeen) : null, me, rx: p.RxBytes || 0, tx: p.TxBytes || 0 })
    return { state: j.BackendState, devices: [map(j.Self, true), ...Object.values(j.Peer || {}).map((p: any) => map(p))] }
  } catch { return { off: 'Tailscale no responde' } }
}
let lanIface = ''
async function arp(): Promise<{ ip: string; mac: string }[]> {
  const r = await run(['arp', '-a'], 8000)
  // the interface the default route uses: the one whose block holds the gateway (x.x.x.1)
  const blocks = r.out.split(/\r?\n(?=Interface:)/)
  const out: { ip: string; mac: string }[] = []
  for (const b of blocks) {
    const m = b.match(/^Interface:\s+(\d+\.\d+\.\d+)\.(\d+)/); if (!m) continue
    if (!/^(192\.168|10\.)/.test(m[1])) continue      // skip WSL/Hyper-V virtual networks
    lanIface = m[1] + '.' + m[2]
    for (const l of b.split(/\r?\n/)) {
      const x = l.trim().match(/^(\d+\.\d+\.\d+\.(\d+))\s+([0-9a-f-]{17})\s+dynamic/i)
      if (x && +x[2] !== 255) out.push({ ip: x[1], mac: x[3].toLowerCase().replace(/-/g, ':') })
    }
  }
  return out
}
function lanList() {
  const now = Date.now()
  return Object.values(st.devices)
    .map(d => ({ ...d, vendor: ((st as any).vendors || {})[d.mac.slice(0, 8)] || '', me: d.ip === lanIface, router: /\.1$/.test(d.ip), online: now - d.last < 15 * 60_000, isNew: !!st.since && d.first - st.since > 120_000 && now - d.first < 24 * 3600_000, randomMac: /^.[26ae]/.test(d.mac) }))
    .sort((a, b) => Number(b.online) - Number(a.online) || a.ip.localeCompare(b.ip, undefined, { numeric: true }))
}
async function refreshLan(sweep = false) {
  if (sweep) {
    const base = (await arp(), lanIface.split('.').slice(0, 3).join('.'))
    if (base) {
      const ips = Array.from({ length: 254 }, (_, i) => `${base}.${i + 1}`)
      for (let i = 0; i < ips.length; i += 64) await Promise.all(ips.slice(i, i + 64).map(ip => run(['ping', '-n', '1', '-w', '400', ip], 3000).catch(() => null)))
      st.scannedAt = Date.now()
    }
  }
  const now = Date.now(); let fresh = 0
  st.since ??= now   // devices seen in the very first scan are the baseline, not "new"
  for (const { ip, mac } of await arp()) {
    const d = st.devices[mac]
    if (d) { d.ip = ip; d.last = now } else { st.devices[mac] = { ip, mac, first: now, last: now }; fresh++ }
  }
  lookupVendors().catch(() => {})
  if (fresh && Object.keys(st.devices).length > fresh) event('red', `${fresh} dispositivo${fresh > 1 ? 's' : ''} nuevo${fresh > 1 ? 's' : ''} en tu Wi-Fi`, 'warn')
  await saveSt()
}
async function pingMs(host: string) {
  const r = await run(['ping', '-n', '3', '-w', '1500', host], 8000)
  const m = r.out.match(/(?:Average|Media)\s*=\s*(\d+)\s*ms/i)
  return m ? +m[1] : null
}
let pubIp = { at: 0, ip: '', isp: '' }
async function publicIp() {
  if (Date.now() - pubIp.at < 10 * 60_000 && pubIp.ip) return pubIp
  try {
    const t = await (await fetch('https://1.1.1.1/cdn-cgi/trace', { signal: AbortSignal.timeout(5000) })).text()
    pubIp = { at: Date.now(), ip: t.match(/^ip=(.*)$/m)?.[1] || '', isp: t.match(/^colo=(.*)$/m)?.[1] ? 'Cloudflare ' + t.match(/^colo=(.*)$/m)![1] : '' }
  } catch {}
  return pubIp
}
let speedBusy = false
async function speedTest() {
  if (speedBusy) throw new Error('Ya hay un test en marcha')
  speedBusy = true
  try {
    const lat: number[] = []
    for (let i = 0; i < 5; i++) { const t = performance.now(); await fetch('https://speed.cloudflare.com/__down?bytes=0', { signal: AbortSignal.timeout(4000) }); lat.push(performance.now() - t) }
    lat.sort((a, b) => a - b)
    const dl = async (bytes: number) => { const t = performance.now(); const b = await (await fetch(`https://speed.cloudflare.com/__down?bytes=${bytes}`, { signal: AbortSignal.timeout(30000) })).arrayBuffer(); return (b.byteLength * 8) / ((performance.now() - t) / 1000) / 1e6 }
    const down = Math.max(await dl(10_000_000), await dl(25_000_000))
    const t = performance.now(); const up = new Uint8Array(8_000_000)
    await fetch('https://speed.cloudflare.com/__up', { method: 'POST', body: up, signal: AbortSignal.timeout(30000) })
    const upMbps = (up.byteLength * 8) / ((performance.now() - t) / 1000) / 1e6
    st.speed = { at: Date.now(), down: Math.round(down), up: Math.round(upMbps), ping: Math.round(lat[2]), jitter: Math.round(lat[4] - lat[0]) }
    await saveSt(); event('red', `test de velocidad: ↓${st.speed.down} ↑${st.speed.up} Mbps · ${st.speed.ping} ms`)
    return st.speed
  } finally { speedBusy = false }
}

// ── PC screen peek ───────────────────────────────────────────────────────────
export function findFfmpeg() {
  const base = join(process.env.LOCALAPPDATA || '', 'Microsoft', 'WinGet', 'Packages')
  try {
    for (const d of require('node:fs').readdirSync(base)) if (/ffmpeg/i.test(d))
      for (const sub of require('node:fs').readdirSync(join(base, d))) { const f = join(base, d, sub, 'bin', 'ffmpeg.exe'); if (existsSync(f)) return f }
  } catch {}
  return 'ffmpeg'
}
const FFMPEG = findFfmpeg()
// ffmpeg's gdigrab: a normal screen recorder (a PowerShell grab gets flagged by Defender, rightly)
async function screenshot(): Promise<Uint8Array> {
  const f = join(tmpdir(), `origen-screen-${Date.now()}.jpg`)
  const r = await run([FFMPEG, '-hide_banner', '-loglevel', 'error', '-f', 'gdigrab', '-i', 'desktop', '-frames:v', '1', '-vf', "scale='min(1800,iw)':-2", '-q:v', '5', '-y', f], 15000).catch((e: any) => ({ code: 1, out: '', err: e.message }))
  try { const b = new Uint8Array(await readFile(f)); unlink(f).catch(() => {}); return b }
  catch { throw new Error('No pude capturar la pantalla' + (r.err ? ': ' + r.err.split('\n')[0] : '')) }
}

// device makers for the Wi-Fi list: only the maker prefix (first half of the MAC) is sent, results cached
let vendorBusy = false
async function lookupVendors() {
  if (vendorBusy) return; vendorBusy = true
  try {
    const v = (st as any).vendors ??= {}
    for (const d of Object.values(st.devices)) {
      const oui = d.mac.slice(0, 8); if (oui in v || /^.[26ae]/.test(d.mac)) continue
      try { const r = await fetch(`https://api.macvendors.com/${oui}`, { signal: AbortSignal.timeout(5000) }); v[oui] = r.ok ? (await r.text()).slice(0, 60) : r.status === 404 ? '' : undefined } catch {}
      if (v[oui] === undefined) delete v[oui]
      await Bun.sleep(1200)
    }
    await saveSt()
  } finally { vendorBusy = false }
}

// ── files ────────────────────────────────────────────────────────────────────
const HOME = homedir()
const ROOTS = [
  ['desktop', 'Escritorio', 'Desktop'], ['documents', 'Documentos', 'Documents'], ['downloads', 'Descargas', 'Downloads'],
  ['pictures', 'Imágenes', 'Pictures'], ['videos', 'Vídeos', 'Videos'], ['music', 'Música', 'Music'],
].map(([id, name, dir]) => {
  const od = join(HOME, 'OneDrive', dir)   // OneDrive-redirected folders win when they exist
  const p = existsSync(od) && (id === 'desktop' || id === 'documents' || id === 'pictures') ? od : join(HOME, dir)
  return { id, name, path: p }
}).filter(r => existsSync(r.path))
const SECRET = /(^\.|^(integrations|app-devices|creds|sys)\.json$|\.hub-key$|^\.env|\.pem$|\.key$|\.pfx$|\.p12$|^id_(rsa|ed25519|ecdsa)|secret|credential|password|token|wallet\.dat$|^auth_info)/i
const OPENABLE = /\.(pdf|txt|md|csv|json|log|docx?|xlsx?|pptx?|odt|ods|rtf|png|jpe?g|gif|webp|heic|bmp|svg|mp4|mov|mkv|avi|webm|mp3|m4a|wav|flac|ogg|zip|7z|rar|psd|ai|blend|html?)$/i
const lc = (s: string) => s.toLowerCase()
function rootOf(p: string) { return ROOTS.find(r => lc(p) === lc(r.path) || lc(p).startsWith(lc(r.path) + sep)) }
export async function safe(p: unknown, mustExist = true): Promise<string> {
  if (typeof p !== 'string' || !p || p.length > 1000 || /[\0]/.test(p)) throw new Error('Ruta no válida')
  const abs = resolve(p)
  const r = rootOf(abs); if (!r) throw new Error('Esa carpeta no está permitida')
  for (const seg of abs.slice(r.path.length).split(sep).filter(Boolean)) if (SECRET.test(seg)) throw new Error('Ese archivo está protegido')
  if (mustExist) {
    const real = await realpath(abs).catch(() => { throw new Error('No existe') })
    if (!rootOf(real)) throw new Error('Esa carpeta no está permitida')   // junctions/links pointing outside
  }
  return abs
}
function kind(name: string, dir: boolean) {
  if (dir) return 'dir'
  const e = lc(extname(name))
  if (/\.(png|jpe?g|gif|webp|heic|bmp|svg)$/.test(e)) return 'img'
  if (/\.(mp4|mov|mkv|avi|webm)$/.test(e)) return 'video'
  if (/\.(mp3|m4a|wav|flac|ogg)$/.test(e)) return 'audio'
  if (/\.(pdf)$/.test(e)) return 'pdf'
  if (/\.(zip|7z|rar|tar|gz)$/.test(e)) return 'zip'
  if (/\.(docx?|odt|rtf|txt|md)$/.test(e)) return 'doc'
  if (/\.(xlsx?|ods|csv)$/.test(e)) return 'sheet'
  if (/\.(js|ts|mjs|py|swift|html?|css|json|sh|ps1|cmd|bat|java|c|cpp|rs|go)$/.test(e)) return 'code'
  if (/\.(exe|msi|lnk|appx)$/.test(e)) return 'app'
  return 'file'
}
async function list(p: string) {
  const dir = await safe(p)
  const ents = await readdir(dir, { withFileTypes: true })
  const items = (await Promise.all(ents.filter(e => !SECRET.test(e.name)).slice(0, 2000).map(async e => {
    try { const s = await stat(join(dir, e.name)); return { name: e.name, dir: s.isDirectory(), size: s.isDirectory() ? null : s.size, mtime: s.mtimeMs, kind: kind(e.name, s.isDirectory()) } } catch { return null }
  }))).filter(Boolean) as any[]
  items.sort((a, b) => Number(b.dir) - Number(a.dir) || a.name.localeCompare(b.name, 'es', { numeric: true, sensitivity: 'base' }))
  const r = rootOf(dir)!
  const crumbs = [{ name: r.name, path: r.path }]
  let acc = r.path
  for (const seg of dir.slice(r.path.length).split(sep).filter(Boolean)) { acc = join(acc, seg); crumbs.push({ name: seg, path: acc }) }
  return { path: dir, root: r.id, crumbs, parent: lc(dir) === lc(r.path) ? null : dirname(dir), items: items.slice(0, 800), more: Math.max(0, items.length - 800) }
}
// looks for a name in every allowed folder, the open one first; a pasted full path goes straight to that item
const plain = (s: string) => lc(s).normalize('NFD').replace(/[\u0300-\u036f]/g, '')
async function search(text: string, from: string) {
  const t = text.trim().replace(/^["']+|["']+$/g, ''); if (t.length < 2 || t.length > 1000) return { items: [], more: false }
  const row = async (full: string) => {
    const s = await stat(full), r = rootOf(full)!, d = s.isDirectory()
    return { name: basename(full), path: full, dir: d, size: d ? null : s.size, mtime: s.mtimeMs, kind: kind(full, d), where: [r.name, ...dirname(full).slice(r.path.length).split(sep).filter(Boolean)] }
  }
  if (/^[a-z]:[\\/]/i.test(t)) return { items: [await row(await safe(t))], more: false, exact: true }
  const want = plain(t).replace(/\//g, sep), byPath = want.includes(sep), end = Date.now() + 8000, MAX = 100
  const queue = [await safe(from), ...ROOTS.map(r => r.path)], seen = new Set<string>(), hits: string[] = []
  let more = false
  for (let i = 0; i < queue.length && !more;) {
    const next = queue.slice(i, i + 24); i += next.length
    const batch = next.filter(d => !seen.has(lc(d)) && seen.add(lc(d)))
    const got = await Promise.all(batch.map(d => readdir(d, { withFileTypes: true }).catch(() => [])))
    got.forEach((ents, n) => { for (const e of ents) {
      if (SECRET.test(e.name) || e.name === 'node_modules' || e.isSymbolicLink()) continue   // links could point outside the allowed folders
      const full = join(batch[n], e.name)
      if (plain(byPath ? full : e.name).includes(want)) hits.push(full)
      if (e.isDirectory()) queue.push(full)
    } })
    more = hits.length > MAX || Date.now() > end
  }
  return { items: (await Promise.all(hits.slice(0, MAX).map(h => row(h).catch(() => null)))).filter(Boolean), more }
}
const MIME: Record<string, string> = { '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.gif': 'image/gif', '.webp': 'image/webp', '.svg': 'image/svg+xml', '.heic': 'image/heic', '.pdf': 'application/pdf', '.mp4': 'video/mp4', '.mov': 'video/quicktime', '.mp3': 'audio/mpeg', '.m4a': 'audio/mp4', '.txt': 'text/plain; charset=utf-8', '.md': 'text/plain; charset=utf-8', '.log': 'text/plain; charset=utf-8', '.json': 'text/plain; charset=utf-8', '.csv': 'text/plain; charset=utf-8' }

// ── HTTP ─────────────────────────────────────────────────────────────────────
export async function handle(req: Request, url: URL, body: any): Promise<Response | null> {
  const p = url.pathname
  if (!p.startsWith('/api/sys/') && !p.startsWith('/api/files/')) return null
  const post = req.method === 'POST'
  const err = (e: any, status = 400) => Response.json({ error: e?.message || String(e) }, { status })
  try {
    if (p === '/api/sys/net' && !post) {
      if (Date.now() - (st.scannedAt || 0) > 6 * 3600_000) refreshLan(true).catch(() => {}); else await refreshLan(false)
      const [ts, ip, gw, net] = await Promise.all([tailscale(), publicIp(), pingMs(lanIface.replace(/\.\d+$/, '.1')), pingMs('1.1.1.1')])
      return Response.json({ tailscale: ts, publicIp: ip.ip, lanIp: lanIface, ping: { router: gw, internet: net }, lan: lanList(), scannedAt: st.scannedAt || null, speed: st.speed || null })
    }
    if (p === '/api/sys/net/scan' && post) { await refreshLan(true); return Response.json({ lan: lanList(), scannedAt: st.scannedAt }) }
    if (p === '/api/sys/net/name' && post) {
      const d = st.devices[String(body.mac || '').toLowerCase()]; if (!d) return err('No encuentro ese dispositivo', 404)
      d.nick = String(body.name || '').trim().slice(0, 40) || undefined; await saveSt(); return Response.json({ ok: true })
    }
    if (p === '/api/sys/speed' && post) return Response.json(await speedTest())
    if (p === '/api/sys/screen' && !post) {
      const img = await screenshot(); event('sistemas', 'vista de la pantalla del PC desde el móvil')
      return new Response(img, { headers: { 'content-type': 'image/jpeg', 'cache-control': 'no-store' } })
    }
    if (p === '/api/sys/lock' && post) { await run(['rundll32.exe', 'user32.dll,LockWorkStation'], 5000); event('sistemas', 'PC bloqueado desde el móvil'); return Response.json({ ok: true }) }

    if (p === '/api/files/roots' && !post) {
      const free = await ps(`(Get-PSDrive C).Free`, 6000).then(r => +r.out.trim() || null).catch(() => null)
      return Response.json({ roots: ROOTS.map(r => ({ id: r.id, name: r.name, path: r.path })), free })
    }
    if (p === '/api/files/list' && !post) return Response.json(await list(url.searchParams.get('path') || ROOTS[0].path))
    if (p === '/api/files/search' && !post) return Response.json(await search(url.searchParams.get('q') || '', url.searchParams.get('path') || ROOTS[0].path))
    if (p === '/api/files/get' && !post) {
      const f = await safe(url.searchParams.get('path'))
      const s = statSync(f); if (s.isDirectory()) return err('Es una carpeta')
      const e = lc(extname(f)), inline = url.searchParams.get('inline') === '1' && MIME[e]
      return new Response(Bun.file(f), { headers: {
        'content-type': MIME[e] || 'application/octet-stream', 'content-length': String(s.size), 'cache-control': 'no-store',
        'content-disposition': `${inline ? 'inline' : 'attachment'}; filename*=UTF-8''${encodeURIComponent(basename(f))}` } })
    }
    if (p === '/api/files/open' && post) {
      const f = await safe(body.path); const isDir = statSync(f).isDirectory()
      if (!isDir && !OPENABLE.test(f)) return err('Por seguridad, desde el móvil solo abro documentos, fotos, vídeos, música y carpetas (no programas).')
      await psLaunch(isDir ? `Start-Process explorer.exe -ArgumentList ${q('"' + f + '"')}` : `Start-Process -FilePath ${q(f)}`)
      event('archivos', `abierto en el PC: ${basename(f)}`); return Response.json({ ok: true })
    }
    if (p === '/api/files/rename' && post) {
      const f = await safe(body.path); const name = String(body.name || '').trim()
      if (!name || /[\\/:*?"<>|]/.test(name) || name.length > 200) return err('Nombre no válido')
      const to = await safe(join(dirname(f), name), false); if (existsSync(to)) return err('Ya existe algo con ese nombre')
      await rename(f, to); event('archivos', `renombrado: ${basename(f)} → ${name}`); return Response.json({ ok: true, path: to })
    }
    if (p === '/api/files/move' && post) {
      const f = await safe(body.path), dir = await safe(body.toDir)
      if (!statSync(dir).isDirectory()) return err('El destino no es una carpeta')
      if (lc(dir + sep).startsWith(lc(f + sep))) return err('No puedes mover una carpeta dentro de sí misma')
      const to = join(dir, basename(f)); if (existsSync(to)) return err('En el destino ya hay algo con ese nombre')
      await rename(f, to).catch(async (e: any) => {
        if (e.code !== 'EXDEV') throw e   // across drives: let Windows copy+delete
        const r = await ps(`Move-Item -LiteralPath ${q(f)} -Destination ${q(to)} -ErrorAction Stop`, 600000); if (r.code) throw new Error(r.err.split('\n')[0])
      })
      event('archivos', `movido: ${basename(f)} → ${basename(dir)}`); return Response.json({ ok: true, path: to })
    }
    if (p === '/api/files/mkdir' && post) {
      const dir = await safe(body.dir); const name = String(body.name || '').trim()
      if (!name || /[\\/:*?"<>|]/.test(name) || name.length > 200) return err('Nombre no válido')
      const to = await safe(join(dir, name), false); if (existsSync(to)) return err('Ya existe')
      await mkdir(to); return Response.json({ ok: true, path: to })
    }
    if (p === '/api/files/trash' && post) {
      const f = await safe(body.path); const isDir = statSync(f).isDirectory()
      const r = await ps(`Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::${isDir ? 'DeleteDirectory' : 'DeleteFile'}(${q(f)}, 'OnlyErrorDialogs', 'SendToRecycleBin')`, 120000)
      if (r.code || existsSync(f)) return err('No se pudo mover a la papelera' + (r.err ? ': ' + r.err.split('\n')[0] : ''))
      event('archivos', `a la papelera: ${basename(f)}`); return Response.json({ ok: true })
    }
    return Response.json({ error: 'no existe' }, { status: 404 })
  } catch (e: any) { return err(e) }
}
