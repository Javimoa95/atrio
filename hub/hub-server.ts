#!/usr/bin/env bun
/**
 * ATRIO HUB — always-on control panel for this PC.
 *
 * Runs on its own (started at Windows login), serves the hub page on
 * http://localhost:18800 (this PC only) and starts/stops/watches:
 *   - JARVIS (node server.mjs, port 3000)
 *   - VisionClaude (Claude Code session with the visionclaude channel, port 18790)
 *   - the Cloudflare tunnel for origen.example.com
 * It also monitors websites, reads service credits, and lets the page chat with
 * JARVIS and with Claude Code (claude -p).
 */
import { readFileSync, writeFileSync, existsSync, mkdirSync, statfsSync, appendFileSync, statSync, openSync, readSync, closeSync, readdirSync } from 'fs'
import { join } from 'path'
import { homedir, cpus, totalmem, freemem, uptime as osUptime, hostname } from 'os'
import { connect as tlsConnect } from 'tls'
import QRCode from 'qrcode'
import * as integ from './integrations'
import * as rides from './rides'
import * as sys from './sys'
import * as ctl from './control'
import * as mailx from './mailx'
import * as banca from './banca'
import * as ocio from './ocio'
import * as latas from './latas'
import * as phone from './phone'
import { type Habit, type Life, dayKey, lifeHabit, lifeHistory, lifeName, lifeStep as stepOn, lifeView as viewOf } from './life-core'

const PORT = Number(process.env.HUB_PORT ?? 18800)
const DIR = import.meta.dir
const LOG_DIR = join(DIR, 'logs')
mkdirSync(LOG_DIR, { recursive: true })
const HOME = homedir()
const JARVIS_DIR = join(HOME, 'Documents', 'JARVIS')
const VC_DIR = join(HOME, 'Documents', 'Codex', 'VisionClaude')
// VisionClaude runs inside a WSL tmux session so its start-up confirmation can be answered from Termius (SSH) too.
// Set VC_TMUX=0 to go back to the old console window.
const VC_TMUX = process.env.VC_TMUX !== '0'
const VC_TMUX_SESSION = 'visionclaude'
const wslPath = (w: string) => '/mnt/' + w[0].toLowerCase() + w.slice(2).replace(/\\/g, '/')
async function vcTmuxStart(): Promise<boolean> {
  const inner = `cd '${wslPath(VC_DIR)}' && cmd.exe /c claude --dangerously-load-development-channels server:visionclaude; sleep 3`
  const sh = `tmux has-session -t ${VC_TMUX_SESSION} 2>/dev/null || tmux new-session -d -s ${VC_TMUX_SESSION} -x 160 -y 45 "${inner}"; tmux set-option -t ${VC_TMUX_SESSION} remain-on-exit off >/dev/null 2>&1; tmux set-option -g window-size latest >/dev/null 2>&1; tmux has-session -t ${VC_TMUX_SESSION} && echo OK`
  const r = await run(['wsl.exe', '-e', 'bash', '-lc', sh], 30000).catch(() => ({ code: 1, out: '', err: '' }))
  return r.out.includes('OK')
}
const VC_STATE = join(HOME, '.claude', 'channels', 'visionclaude')
const CLOUDFLARED = 'C:\\Program Files (x86)\\cloudflared\\cloudflared.exe'
const CLOUDFLARED_CFG = join(HOME, '.cloudflared', 'config.yml')
const NODE = Bun.which('node') ?? 'C:\\Program Files\\nodejs\\node.exe'
const CLAUDE = Bun.which('claude') ?? 'claude'
const CHROME = ['C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe', 'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe'].find(existsSync)
// Page key: only the hub page (which gets it embedded) may call the API. Kept in a file so an
// open hub window keeps working when the hub restarts.
const KEY_FILE = join(DIR, '.hub-key')
const KEY = (() => {
  try { const k = readFileSync(KEY_FILE, 'utf8').trim(); if (k.length >= 32) return k } catch {}
  const k = crypto.randomUUID() + crypto.randomUUID(); writeFileSync(KEY_FILE, k); return k
})()
const UPLOAD_DIR = join(DIR, 'uploads')
const CHROME_PROFILE = join(DIR, 'chrome-profile')

function hubLog(msg: string) {
  const line = `${new Date().toISOString()} ${msg}\n`
  process.stdout.write(line)
  try { appendFileSync(join(LOG_DIR, 'hub.log'), line) } catch {}
}

// ── config ──────────────────────────────────────────────────────────────────
const CONFIG_FILE = join(DIR, 'config.json')
type Site = { name: string; url: string }
type Config = {
  sites: Site[]
  links: { name: string; url: string; group: string; note?: string }[]
  weather: { name: string; lat: number; lon: number }
  autostart: { jarvis: boolean; tunnel: boolean; visionclaude: boolean }
  claudeCodeDir: string
}
const DEFAULT_CONFIG: Config = {
  sites: [
    { name: 'example.org', url: 'https://example.org' },
    { name: 'example.com', url: 'https://example.com' },
    { name: 'shop.example.com', url: 'https://shop.example.com' },
    { name: 'origen.example.com', url: 'https://origen.example.com/health' },
  ],
  links: [
    { name: 'Cloudflare', url: 'https://dash.cloudflare.com', group: 'Paneles' },
    { name: 'Meta Developers', url: 'https://developers.facebook.com/apps', group: 'Paneles' },
  ],
  weather: { name: 'Madrid', lat: 40.4168, lon: -3.7038 },
  autostart: { jarvis: false, tunnel: false, visionclaude: false },
  claudeCodeDir: join(HOME, 'Documents'),
}
function loadConfig(): Config {
  try {
    const c = JSON.parse(readFileSync(CONFIG_FILE, 'utf8'))
    return { ...DEFAULT_CONFIG, ...c, autostart: { ...DEFAULT_CONFIG.autostart, ...(c.autostart ?? {}) } }
  } catch {
    writeFileSync(CONFIG_FILE, JSON.stringify(DEFAULT_CONFIG, null, 2))
    return structuredClone(DEFAULT_CONFIG)
  }
}
let config = loadConfig()
function saveConfig() { writeFileSync(CONFIG_FILE, JSON.stringify(config, null, 2)) }

function readEnvFile(path: string): Record<string, string> {
  const out: Record<string, string> = {}
  try {
    for (const raw of readFileSync(path, 'utf8').split('\n')) {
      const m = raw.replace(/\r$/, '').match(/^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$/)
      if (m) out[m[1]] = m[2].trim().replace(/^["']|["']$/g, '')
    }
  } catch {}
  return out
}

// ── helpers ─────────────────────────────────────────────────────────────────
async function run(cmd: string[], timeoutMs = 15000): Promise<{ code: number; out: string; err: string }> {
  const p = Bun.spawn(cmd, { stdout: 'pipe', stderr: 'pipe', windowsHide: true })
  const timer = setTimeout(() => p.kill(), timeoutMs)
  const [out, err] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text()])
  const code = await p.exited
  clearTimeout(timer)
  return { code, out, err }
}
const ps = (script: string, timeoutMs?: number) => run(['powershell.exe', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script], timeoutMs)
// For starting programs: don't capture output, or the new program inherits the pipe and the call never ends
async function psLaunch(script: string) {
  const p = Bun.spawn(['powershell.exe', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', script], { stdin: 'ignore', stdout: 'ignore', stderr: 'ignore', windowsHide: true })
  await Promise.race([p.exited, Bun.sleep(20_000)])
}
const q = (s: string) => `'${s.replace(/'/g, "''")}'` // PowerShell single-quoted string

type Proc = { pid: number; ppid: number; name: string; cmd: string }
let procCache = { at: 0, list: [] as Proc[] }
let procBusy: Promise<Proc[]> | null = null
async function processes(): Promise<Proc[]> {
  if (Date.now() - procCache.at < 4000) return procCache.list
  if (!procBusy) procBusy = processesNow().finally(() => { procBusy = null })
  return procBusy
}
async function processesNow(): Promise<Proc[]> {
  const r = await ps(`Get-CimInstance Win32_Process -Filter "Name='node.exe' or Name='cloudflared.exe' or Name='claude.exe' or Name='cmd.exe'" | Select-Object ProcessId,ParentProcessId,Name,CommandLine | ConvertTo-Json -Compress`)
  let arr: any[] = []
  try { const j = JSON.parse(r.out || '[]'); arr = Array.isArray(j) ? j : [j] } catch {}
  procCache = { at: Date.now(), list: arr.map(p => ({ pid: p.ProcessId, ppid: p.ParentProcessId, name: String(p.Name).toLowerCase(), cmd: p.CommandLine ?? '' })) }
  return procCache.list
}
let netCache = { at: 0, out: '' }, netBusy: Promise<string> | null = null
async function netstatOut(): Promise<string> {
  if (Date.now() - netCache.at < 2000) return netCache.out
  if (!netBusy) netBusy = run(['netstat.exe', '-ano', '-p', 'tcp']).then(r => { netCache = { at: Date.now(), out: r.out }; return r.out }).finally(() => { netBusy = null })
  return netBusy
}
async function listeningPid(port: number): Promise<number | null> {
  for (const line of (await netstatOut()).split('\n')) {
    const m = line.trim().match(/^TCP\s+\S+:(\d+)\s+\S+\s+LISTENING\s+(\d+)/)
    if (m && Number(m[1]) === port) return Number(m[2])
  }
  return null
}
async function killTree(pid: number) { await run(['taskkill.exe', '/PID', String(pid), '/T', '/F']) }

async function probe(url: string, timeoutMs = 8000, init: RequestInit = {}) {
  const t = performance.now()
  try {
    const r = await integ.edgeFetch(url, { redirect: 'manual', ...init }, timeoutMs)
    return { ok: r.status < 400, status: r.status, ms: Math.round(performance.now() - t), res: r as Response | undefined, error: undefined as string | undefined, viaEdge: !!r.viaEdge }
  } catch (e) {
    return { ok: false, status: 0, ms: Math.round(performance.now() - t), res: undefined, error: String((e as Error)?.message ?? e).slice(0, 120), viaEdge: false }
  }
}
const cache: Record<string, { at: number; data: unknown }> = {}
const cacheBusy: Record<string, Promise<any> | undefined> = {}
async function cached<T>(key: string, maxAgeMs: number, fn: () => Promise<T>): Promise<T> {
  const c = cache[key]
  if (c && Date.now() - c.at < maxAgeMs) return c.data as T
  if (!cacheBusy[key]) cacheBusy[key] = fn().then(data => { cache[key] = { at: Date.now(), data }; return data }).finally(() => { cacheBusy[key] = undefined })
  return cacheBusy[key] as Promise<T>
}

// ── events (shown in the hub's activity feed) ───────────────────────────────
type HubEvent = { ts: string; source: string; text: string; level?: 'info' | 'warn' | 'bad' }
const events: HubEvent[] = []
function event(source: string, text: string, level: HubEvent['level'] = 'info') {
  events.unshift({ ts: new Date().toISOString(), source, text, level })
  if (events.length > 100) events.length = 100
  hubLog(`[${source}] ${text}`)
}

// ── services ────────────────────────────────────────────────────────────────
type ServiceId = 'jarvis' | 'tunnel' | 'visionclaude'
const manualStop: Record<ServiceId, boolean> = { jarvis: false, tunnel: false, visionclaude: false }
const lastStart: Record<ServiceId, number> = { jarvis: 0, tunnel: 0, visionclaude: 0 }

async function serviceState(id: ServiceId): Promise<{ running: boolean; pid: number | null; detail: string }> {
  if (id === 'jarvis') {
    const pid = await listeningPid(3000)
    return { running: !!pid, pid, detail: pid ? 'puerto 3000' : 'apagado' }
  }
  if (id === 'tunnel') {
    const p = (await processes()).find(p => p.name === 'cloudflared.exe' && /run\s+visionclaude/i.test(p.cmd))
    return { running: !!p, pid: p?.pid ?? null, detail: p ? 'cloudflared' : 'apagado' }
  }
  const procs = await processes()
  const p = procs.find(p => p.name === 'claude.exe' && /server:visionclaude/i.test(p.cmd))
  const port = await listeningPid(18790)
  return { running: !!p, pid: p?.pid ?? null, waiting: !!p && !port, detail: p ? (port ? 'canal en 18790' : 'esperando tu Enter (Termius o «Mostrar ventana»)') : 'apagado' }
}

async function startService(id: ServiceId, why = 'manual', visible = false) {
  const st = await serviceState(id)
  if (st.running) return { ok: true, already: true }
  manualStop[id] = false
  lastStart[id] = Date.now()
  procCache.at = 0; netCache.at = 0; statusAt = 0
  if (id === 'jarvis') {
    await psLaunch(`Start-Process -FilePath ${q(NODE)} -ArgumentList '--env-file-if-exists=.env','server.mjs' -WorkingDirectory ${q(JARVIS_DIR)} -WindowStyle Hidden ` +
      `-RedirectStandardOutput ${q(join(LOG_DIR, 'jarvis.out.log'))} -RedirectStandardError ${q(join(LOG_DIR, 'jarvis.err.log'))}`)
  } else if (id === 'tunnel') {
    await psLaunch(`Start-Process -FilePath ${q(CLOUDFLARED)} -ArgumentList 'tunnel','--config',${q('"' + CLOUDFLARED_CFG + '"')},'run','visionclaude' -WindowStyle Hidden ` +
      `-RedirectStandardOutput ${q(join(LOG_DIR, 'tunnel.out.log'))} -RedirectStandardError ${q(join(LOG_DIR, 'tunnel.log'))}`)
  } else if (VC_TMUX && await vcTmuxStart()) {
    // in tmux: press Enter from Termius (or "Mostrar ventana" in the HUD, which opens the tmux session here)
    vcWindow = { pid: null, shown: false }
    vcAsked = 0
  } else {
    // Claude Code asks you to confirm the development channel at every start, so its window opens
    // (a classic console, so the hub can hide it): press Enter, and the hub hides it once the channel is up.
    vcWindow = { pid: null, shown: false }
    await psLaunch(`Start-Process -FilePath conhost.exe -ArgumentList 'cmd.exe','/c',${q('"' + join(DIR, 'start-visionclaude.cmd') + '"')} -WorkingDirectory ${q(VC_DIR)} -WindowStyle Normal`)
  }
  event(id, `iniciado (${why})`)
  return { ok: true }
}

async function stopService(id: ServiceId) {
  manualStop[id] = true
  const st = await serviceState(id)
  if (!st.running || !st.pid) return { ok: true, already: true }
  let pid = st.pid
  if (id !== 'tunnel') {
    // close the console window too: kill the cmd.exe that hosts it, if any
    const list = await processes()
    const parent = list.find(p => p.pid === list.find(x => x.pid === pid)?.ppid)
    if (parent && parent.name === 'cmd.exe') pid = parent.pid
  }
  await killTree(pid)
  procCache.at = 0; netCache.at = 0; statusAt = 0
  event(id, 'detenido (manual)')
  return { ok: true }
}

// VisionClaude's console window: hidden automatically once its channel runs, unless you asked to see it
let vcWindow: { pid: number | null; shown: boolean } = { pid: null, shown: false }
async function vcConsole(pid: number, action: 'hide' | 'show') {
  const r = await run(['powershell.exe', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', join(DIR, 'console-window.ps1'), '-ProcessId', String(pid), '-Action', action], 15000)
  return r.out.trim()
}
let vcTmuxSeen = { at: 0, yes: false }
async function vcInTmux() {
  if (Date.now() - vcTmuxSeen.at < 10_000) return vcTmuxSeen.yes
  const r = await run(['wsl.exe', '-e', 'tmux', 'has-session', '-t', VC_TMUX_SESSION], 10000).catch(() => ({ code: 1, out: '', err: '' }))
  vcTmuxSeen = { at: Date.now(), yes: r.code === 0 }
  return vcTmuxSeen.yes
}
let vcAsked = 0   // pid we already sent the "press Enter" notification for
let vcWaitSince = 0
async function vcNeedsEnter(st: { running: boolean; pid: number | null; waiting?: boolean }) {
  if (!st.running || !st.waiting || !st.pid) { vcWaitSince = 0; return }
  if (!vcWaitSince) vcWaitSince = Date.now()
  if (vcAsked === st.pid || Date.now() - vcWaitSince < 20_000) return
  vcAsked = st.pid
  event('visionclaude', 'esperando tu Enter: aviso enviado al móvil')
  jarvisNotify('VisionClaude espera tu Enter', 'Abre Termius → «VisionClaude» y pulsa Enter para cargar el canal de las gafas.', '').catch(() => {})
}
async function autoHideVisionClaude(st: { running: boolean; pid: number | null; waiting?: boolean }) {
  if (VC_TMUX && await vcInTmux()) return
  if (!st.running || !st.pid || st.waiting || vcWindow.shown || vcWindow.pid === st.pid) return
  vcWindow.pid = st.pid
  const r = await vcConsole(st.pid, 'hide')
  event('visionclaude', r === 'ok' ? 'canal en marcha: ventana ocultada' : `no se pudo ocultar la ventana (${r})`)
}

// Watchdog: keeps auto-start services running, unless you stopped them by hand.
async function watchdog() {
  for (const id of ['jarvis', 'tunnel', 'visionclaude'] as ServiceId[]) {
    if (!config.autostart[id] || manualStop[id]) continue
    if (Date.now() - lastStart[id] < 120_000) continue // give it time; no restart loops
    try {
      const st = await serviceState(id)
      if (!st.running) {
        event(id, lastStart[id] ? 'se había parado: reiniciando' : 'arranque automático', lastStart[id] ? 'warn' : 'info')
        await startService(id, 'automático')
      }
    } catch (e) { hubLog(`watchdog ${id}: ${e}`) }
  }
}

// ── websites monitor ────────────────────────────────────────────────────────
type Check = { ts: number; ok: boolean; status: number; ms: number; error?: string; location?: string; note?: string }
type SiteInfo = { name: string; url: string; checks: Check[]; headers?: Record<string, string>; title?: string; tlsExpires?: string; tlsIssuer?: string }
const SITES_FILE = join(LOG_DIR, 'sites.json')
let sites: Record<string, SiteInfo> = {}
try { sites = JSON.parse(readFileSync(SITES_FILE, 'utf8')) } catch {}

function tlsInfo(host: string): Promise<{ expires?: string; issuer?: string }> {
  return new Promise(resolve => {
    try {
      const s = tlsConnect({ host, port: 443, servername: host, timeout: 6000 }, () => {
        const c = s.getPeerCertificate()
        resolve({ expires: c?.valid_to ? new Date(c.valid_to).toISOString() : undefined, issuer: c?.issuer?.O ?? c?.issuer?.CN })
        s.end()
      })
      s.on('error', () => resolve({}))
      s.on('timeout', () => { s.destroy(); resolve({}) })
    } catch { resolve({}) }
  })
}

async function checkSite(s: Site) {
  const info: SiteInfo = sites[s.name] ?? { name: s.name, url: s.url, checks: [] }
  info.url = s.url
  const p = await probe(s.url, 10000, { headers: { 'user-agent': 'OrigenHub/1.0 (monitor)' } })
  const check: Check = { ts: Date.now(), ok: p.ok, status: p.status, ms: p.ms, error: p.error, location: p.res?.headers.get('location') ?? undefined, ...(p.viaEdge ? { note: 'Funciona, pero tu operador bloquea su IP de Cloudflare (¿LaLiga?): desde fuera de casa se ve bien' } : {}) }
  if (p.res) {
    const h: Record<string, string> = {}
    for (const k of ['server', 'content-type', 'cache-control', 'cf-cache-status', 'x-powered-by', 'location', 'strict-transport-security', 'date']) {
      const v = p.res.headers.get(k); if (v) h[k] = v
    }
    info.headers = h
    if ((h['content-type'] ?? '').includes('text/html') && p.status < 300) {
      try { const html = (await p.res.text()).slice(0, 65536); info.title = html.match(/<title[^>]*>([^<]*)<\/title>/i)?.[1]?.trim() } catch {}
    } else { try { await p.res.arrayBuffer() } catch {} }
  }
  const prev = info.checks[info.checks.length - 1]
  if (prev && prev.ok !== check.ok) event('web', `${s.name} ${check.ok ? 'vuelve a estar en línea' : `CAÍDO (${check.error ?? 'HTTP ' + check.status})`}`, check.ok ? 'info' : 'bad')
  info.checks.push(check)
  if (info.checks.length > 1440) info.checks.splice(0, info.checks.length - 1440) // ~24 h at 1/min
  try {
    const host = new URL(s.url).hostname
    if (!info.tlsExpires || Math.random() < 0.05) { const t = await tlsInfo(host); info.tlsExpires = t.expires; info.tlsIssuer = t.issuer }
  } catch {}
  sites[s.name] = info
}
async function checkAllSites() {
  await Promise.all(config.sites.map(checkSite))
  for (const k of Object.keys(sites)) if (!config.sites.some(s => s.name === k)) delete sites[k]
  try { writeFileSync(SITES_FILE, JSON.stringify(sites)) } catch {}
}
function siteSummary(i: SiteInfo) {
  const last = i.checks[i.checks.length - 1]
  const day = i.checks.filter(c => c.ts > Date.now() - 86400_000)
  const up = day.length ? Math.round(1000 * day.filter(c => c.ok).length / day.length) / 10 : null
  const okMs = day.filter(c => c.ok).map(c => c.ms)
  return { name: i.name, url: i.url, last, uptime24h: up, avgMs: okMs.length ? Math.round(okMs.reduce((a, b) => a + b, 0) / okMs.length) : null,
    spark: i.checks.slice(-30).map(c => (c.ok ? c.ms : 0)), tlsExpires: i.tlsExpires }
}

// ── credits ─────────────────────────────────────────────────────────────────
async function credits() {
  const vcEnv = readEnvFile(join(VC_STATE, '.env'))
  const jEnv = readEnvFile(join(JARVIS_DIR, '.env'))
  const out: any[] = []
  const add = (x: any) => out.push(x)
  const tasks: Promise<void>[] = []

  if (vcEnv.ELEVENLABS_API_KEY) tasks.push((async () => {
    try {
      const r = await fetch('https://api.elevenlabs.io/v1/user/subscription', { headers: { 'xi-api-key': vcEnv.ELEVENLABS_API_KEY }, signal: AbortSignal.timeout(8000) })
      const j: any = await r.json()
      if (!r.ok) throw new Error(j?.detail?.message ?? `HTTP ${r.status}`)
      add({ id: 'elevenlabs', name: 'ElevenLabs (voz gafas)', kind: 'quota', used: j.character_count, limit: j.character_limit, unit: 'caracteres',
        left: j.character_limit - j.character_count, resets: j.next_character_count_reset_unix ? j.next_character_count_reset_unix * 1000 : null, plan: j.tier, link: 'https://elevenlabs.io/app/subscription' })
    } catch (e) { add({ id: 'elevenlabs', name: 'ElevenLabs (voz gafas)', error: String((e as Error).message), link: 'https://elevenlabs.io/app/subscription' }) }
  })())

  if (jEnv.TWILIO_ACCOUNT_SID && jEnv.TWILIO_AUTH_TOKEN) tasks.push((async () => {
    try {
      const auth = 'Basic ' + btoa(`${jEnv.TWILIO_ACCOUNT_SID}:${jEnv.TWILIO_AUTH_TOKEN}`)
      const r = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${jEnv.TWILIO_ACCOUNT_SID}/Balance.json`, { headers: { authorization: auth }, signal: AbortSignal.timeout(8000) })
      const j: any = await r.json()
      if (!r.ok) throw new Error(j?.message ?? `HTTP ${r.status}`)
      add({ id: 'twilio', name: 'Twilio (llamadas)', kind: 'money', balance: Number(j.balance), currency: j.currency, link: 'https://console.twilio.com/us1/billing/manage-billing/billing-overview' })
    } catch (e) { add({ id: 'twilio', name: 'Twilio (llamadas)', error: String((e as Error).message), link: 'https://console.twilio.com' }) }
  })())

  if (jEnv.BLAND_API_KEY) tasks.push((async () => {
    try {
      const r = await fetch('https://api.bland.ai/v1/me', { headers: { authorization: jEnv.BLAND_API_KEY }, signal: AbortSignal.timeout(8000) })
      const j: any = await r.json()
      if (!r.ok) throw new Error(j?.message ?? `HTTP ${r.status}`)
      const bal = j?.billing?.current_balance ?? j?.data?.billing?.current_balance ?? j?.current_balance
      add({ id: 'bland', name: 'Bland (llamadas IA)', kind: 'money', balance: bal != null ? Number(bal) : null, currency: 'USD', link: 'https://app.bland.ai' })
    } catch (e) { add({ id: 'bland', name: 'Bland (llamadas IA)', error: String((e as Error).message) === 'HTTP 401' ? 'Bland rechaza la clave (JARVIS llama con Twilio)' : String((e as Error).message), link: 'https://app.bland.ai' }) }
  })())

  // JARVIS voice (Azure) usage comes from JARVIS itself
  tasks.push((async () => {
    const p = await probe('http://127.0.0.1:3000/api/system', 3000)
    if (p.ok && p.res) {
      const j: any = await p.res.json().catch(() => null)
      const t = j?.tts
      const n = new Date(), next = Date.UTC(n.getUTCFullYear(), n.getUTCMonth() + 1, 1)
      if (t?.limit) add({ id: 'azure', name: 'Azure (voz JARVIS)', kind: 'quota', used: t.used, limit: t.limit, left: t.limit - t.used, unit: 'caracteres/mes', resets: next, link: 'https://portal.azure.com' })
    }
  })())
  await Promise.all(tasks)
  // services with no balance API: links only
  if (jEnv.ANTHROPIC_API_KEY) add({ id: 'anthropic', name: 'Anthropic API (JARVIS)', kind: 'link', link: 'https://console.anthropic.com/settings/billing' })
  if (jEnv.OPENAI_API_KEY) add({ id: 'openai', name: 'OpenAI (voz en tiempo real)', kind: 'link', link: 'https://platform.openai.com/settings/organization/billing/overview' })
  add({ id: 'claude', name: 'Claude (suscripción)', kind: 'link', link: 'https://claude.ai/settings/usage' })
  add({ id: 'lovable', name: 'Lovable', kind: 'link', link: 'https://lovable.dev/settings' })
  const order = ['elevenlabs', 'azure', 'twilio', 'bland', 'anthropic', 'openai', 'claude', 'lovable']
  return out.sort((a, b) => order.indexOf(a.id) - order.indexOf(b.id))
}

// Credit renewals: remembers each quota's reset date and usage; when a quota renews, JARVIS tells you
// (notification on the phone, a pop-up on open screens, and he mentions it the next time you talk).
const CREDIT_STATE = join(LOG_DIR, 'credits-state.json')
let creditState: Record<string, { resets: number | null; used: number; notified?: number }> = {}
try { creditState = JSON.parse(readFileSync(CREDIT_STATE, 'utf8')) } catch {}
async function jarvisNotify(title: string, body: string, note = '') {
  try {
    const r = await fetch('http://127.0.0.1:3000/api/notify', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ title, body, note }), signal: AbortSignal.timeout(20000) })
    const j: any = await r.json().catch(() => ({}))
    if (!r.ok) throw new Error(j.error ?? `HTTP ${r.status}`)
    return { ok: true, pushed: j.pushed ?? 0, pushError: j.pushError ?? '' }
  } catch (e) { return { ok: false, error: String((e as Error).message) } }
}
async function checkCreditResets(list: any[]) {
  let changed = false
  for (const c of list) {
    if (c.kind !== 'quota' || c.error || typeof c.used !== 'number') continue
    const prev = creditState[c.id]
    // renewed = the renewal date moved forward, or usage dropped sharply
    const renewed = !!prev && ((!!prev.resets && !!c.resets && c.resets > prev.resets + 3600_000) || c.used < prev.used * 0.5 - 100)
    if (renewed && prev.notified !== c.resets) {
      const left = Number(c.left).toLocaleString('es-ES')
      const when = c.resets ? new Date(c.resets).toLocaleDateString('es-ES', { day: 'numeric', month: 'long' }) : ''
      const body = `${c.name}: se han renovado los créditos. Tienes ${left} ${c.unit} disponibles${when ? `; la próxima renovación es el ${when}` : ''}.`
      const r = await jarvisNotify('Créditos renovados', body, `El hub del PC ha detectado que se han renovado los créditos de ${c.name}: ahora hay ${left} ${c.unit} disponibles. Díselo al usuario brevemente la próxima vez que hable contigo.`)
      event('créditos', r.ok ? `${c.name} renovado · aviso de JARVIS ${r.pushed ? 'enviado al móvil' : 'en pantalla (' + (r.pushError || 'sin móvil') + ')'}` : `${c.name} renovado · JARVIS no pudo avisar (${r.error})`, r.ok ? 'info' : 'warn')
      if (!r.ok) continue // JARVIS off: try again on the next check
      creditState[c.id] = { resets: c.resets ?? null, used: c.used, notified: c.resets }
    } else creditState[c.id] = { resets: c.resets ?? null, used: c.used, notified: prev?.notified }
    changed = true
  }
  if (changed) try { writeFileSync(CREDIT_STATE, JSON.stringify(creditState, null, 1)) } catch {}
}
async function creditsChecked() { const list = await credits(); await checkCreditResets(list).catch(() => {}); return list }
// checks every 10 minutes even when no hub window is open
setInterval(() => { delete cache.credits; cached('credits', 10 * 60_000, creditsChecked).catch(() => {}) }, 10 * 60_000)

// ── PC stats ────────────────────────────────────────────────────────────────
let prevCpu = cpus().map(c => c.times)
function cpuPercent(): number {
  const now = cpus().map(c => c.times)
  let idle = 0, total = 0
  now.forEach((t, i) => {
    const p = prevCpu[i] ?? t
    idle += t.idle - p.idle
    total += (t.user - p.user) + (t.nice - p.nice) + (t.sys - p.sys) + (t.idle - p.idle) + (t.irq - p.irq)
  })
  prevCpu = now
  return total > 0 ? Math.max(0, Math.min(100, Math.round(100 * (1 - idle / total)))) : 0
}
let cpuNow = 0
setInterval(() => { cpuNow = cpuPercent() }, 2000)

// ── full status ─────────────────────────────────────────────────────────────
let uiCmd: { seq: number, at: number, view: string, sec: string, note: string } | null = null
// /api/status is asked every few seconds by every open page: answer from the latest snapshot
// (at most a few seconds old) and refresh it in the background, so no request waits for PowerShell.
let statusSnap: any = null, statusAt = 0, statusBusy: Promise<any> | null = null
function refreshStatus() {
  if (!statusBusy) statusBusy = status().then(s => { statusSnap = s; statusAt = Date.now(); return s }).finally(() => { statusBusy = null })
  return statusBusy
}
async function fastStatus() {
  const age = Date.now() - statusAt
  if (statusSnap && age < 20_000) { if (age > 2500) refreshStatus().catch(() => {}); return { ...statusSnap, events: events.slice(0, 30), now: Date.now() } }
  return refreshStatus()
}
function freshStatusSoon() { procCache.at = 0; netCache.at = 0; setTimeout(() => refreshStatus().catch(() => {}), 1500) }
async function status() {
  const [jarvisSt, tunnelSt, vcSt] = await Promise.all((['jarvis', 'tunnel', 'visionclaude'] as ServiceId[]).map(serviceState))
  autoHideVisionClaude(vcSt).catch(() => {})
  vcNeedsEnter(vcSt).catch(() => {})
  const [jarvis, vc, tunnel, weather, cred] = await Promise.all([
    (async () => {
      if (!jarvisSt.running) return null
      const p = await probe('http://127.0.0.1:3000/api/system', 3000)
      return p.ok && p.res ? { ms: p.ms, ...(await p.res.json().catch(() => ({}))) } : null
    })(),
    (async () => {
      const p = await probe('http://127.0.0.1:18790/hub/api/vc', 3000)
      if (p.ok && p.res) return await p.res.json().catch(() => null)
      const h = await probe('http://127.0.0.1:18790/health', 3000) // older channel server
      return h.ok && h.res ? { legacy: true, ...(await h.res.json().catch(() => ({}))) } : null
    })(),
    cached('tunnel', 20_000, async () => {
      const p = await probe((process.env.ATRIO_URL || 'https://origen.example.com') + '/health', 6000)
      try { await p.res?.arrayBuffer() } catch {}
      return { ok: p.ok, ms: p.ms, status: p.status, error: p.error }
    }),
    cached('weather', 10 * 60_000, async () => {
      const w = config.weather
      try {
        const r = await fetch(`https://api.open-meteo.com/v1/forecast?latitude=${w.lat}&longitude=${w.lon}` +
          `&current=temperature_2m,weather_code,wind_speed_10m,is_day&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=auto&forecast_days=4`,
          { signal: AbortSignal.timeout(8000) })
        return { name: w.name, ...(await r.json()) }
      } catch (e) { return { name: w.name, error: String(e) } }
    }),
    cached('credits', 10 * 60_000, creditsChecked),
  ])
  let disk: { total: number; free: number } | null = null
  try { const f = statfsSync('C:\\'); disk = { total: f.blocks * f.bsize, free: f.bavail * f.bsize } } catch {}
  return {
    now: Date.now(),
    services: {
      jarvis: { ...jarvisSt, autostart: config.autostart.jarvis, manualStop: manualStop.jarvis },
      tunnel: { ...tunnelSt, autostart: config.autostart.tunnel, manualStop: manualStop.tunnel, health: tunnel },
      visionclaude: { ...vcSt, autostart: config.autostart.visionclaude, manualStop: manualStop.visionclaude, windowShown: vcWindow.shown || vcWindow.pid !== vcSt.pid },
    },
    jarvis, vc, weather, credits: cred, claude: usageForPage(),
    sites: config.sites.map(s => siteSummary(sites[s.name] ?? { name: s.name, url: s.url, checks: [] })),
    events: events.slice(0, 30),
    pc: { host: hostname(), cpu: cpuNow, cores: cpus().length, memTotal: totalmem(), memFree: freemem(), uptime: Math.round(osUptime()), disk },
  }
}

// ── log tail ────────────────────────────────────────────────────────────────
function tail(file: string, maxBytes = 48_000): string {
  try {
    const size = statSync(file).size
    const fd = openSync(file, 'r')
    const len = Math.min(size, maxBytes)
    const buf = Buffer.alloc(len)
    readSync(fd, buf, 0, len, size - len)
    closeSync(fd)
    return buf.toString('utf8')
  } catch { return '' }
}
const LOG_FILES: Record<string, string[]> = {
  jarvis: ['jarvis.out.log', 'jarvis.err.log'],
  tunnel: ['tunnel.log'],
  hub: ['hub.log'],
}

// ── Claude Code (claude -p) ─────────────────────────────────────────────────
let ccProc: ReturnType<typeof Bun.spawn> | null = null
function claudeCodeStream(text: string, sessionId: string | undefined, cwd: string): Response {
  if (ccProc) return Response.json({ error: 'Claude Code ya está trabajando en otra petición' }, { status: 409 })
  mkdirSync(UPLOAD_DIR, { recursive: true })
  const args = [CLAUDE, '-p', text, '--output-format', 'stream-json', '--verbose', '--permission-mode', 'acceptEdits', '--add-dir', UPLOAD_DIR]
  if (sessionId) args.push('--resume', sessionId)
  const dir = existsSync(cwd) ? cwd : config.claudeCodeDir
  hubLog(`[claude-code] ${dir}: ${text.slice(0, 80)}`)
  const proc = Bun.spawn(args, { cwd: dir, stdout: 'pipe', stderr: 'pipe', stdin: 'ignore', windowsHide: true })
  ccProc = proc
  const stream = new ReadableStream({
    async start(ctrl) {
      const enc = new TextEncoder()
      ctrl.enqueue(enc.encode(JSON.stringify({ type: 'hub', cwd: dir }) + '\n'))
      const errText = new Response(proc.stderr).text()
      const dec = new TextDecoder(); let pending = ''
      for await (const chunk of proc.stdout as any) {
        ctrl.enqueue(chunk)
        pending += dec.decode(chunk, { stream: true })
        let i; while ((i = pending.indexOf('\n')) >= 0) { usageFromLine(pending.slice(0, i), 'cc'); pending = pending.slice(i + 1) }
      }
      const code = await proc.exited
      const err = (await errText).trim()
      if (code !== 0) ctrl.enqueue(enc.encode(JSON.stringify({ type: 'hub_error', code, error: err.slice(-800) }) + '\n'))
      ccProc = null
      ctrl.close()
    },
    cancel() { try { proc.kill() } catch {}; ccProc = null },
  })
  return new Response(stream, { headers: { 'content-type': 'application/x-ndjson; charset=utf-8', 'cache-control': 'no-store' } })
}

// ── Claude subscription usage (5-hour and weekly windows) and context per session ──
// Claude Code reports both in its stream-json output: a rate_limit_event with the windows' utilisation,
// and a result with the tokens in context. The hub reads them from every Claude Code chat it runs, and
// runs a tiny Haiku request every 30 minutes so the numbers stay fresh.
type Win = { pct: number; resetsAt: number | null; status: string }
const USAGE_FILE = join(LOG_DIR, 'claude-usage.json')
let claudeUsage: { fiveHour: Win | null; sevenDay: Win | null; at: number; overage?: string; ctx: Record<string, any>; windows: Record<string, number> } =
  { fiveHour: null, sevenDay: null, at: 0, ctx: {}, windows: {} }
try { claudeUsage = { ...claudeUsage, ...JSON.parse(readFileSync(USAGE_FILE, 'utf8')) } } catch {}
const saveUsage = () => { try { writeFileSync(USAGE_FILE, JSON.stringify(claudeUsage)) } catch {} }
function usageFromLine(line: string, src: 'cc' | 'probe') {
  if (!line.includes('rate_limit_event') && !line.includes('"result"')) return
  let e: any; try { e = JSON.parse(line) } catch { return }
  if (e.type === 'rate_limit_event') {
    const w = e.rate_limit_info?.unifiedWindows ?? {}
    const win = (x: any): Win | null => x ? { pct: Math.round((x.utilization ?? 0) * 100), resetsAt: x.resetsAt ? x.resetsAt * 1000 : null, status: x.status ?? '' } : null
    if (w.five_hour) claudeUsage.fiveHour = win(w.five_hour)
    if (w.seven_day) claudeUsage.sevenDay = win(w.seven_day)
    if (!w.five_hour && e.rate_limit_info?.rateLimitType === 'five_hour') claudeUsage.fiveHour = { pct: claudeUsage.fiveHour?.pct ?? 0, resetsAt: (e.rate_limit_info.resetsAt ?? 0) * 1000, status: e.rate_limit_info.status }
    claudeUsage.overage = e.rate_limit_info?.isUsingOverage ? 'usando crédito extra' : ''
    claudeUsage.at = Date.now(); saveUsage()
  } else if (e.type === 'result') {
    for (const [model, m] of Object.entries<any>(e.modelUsage ?? {})) if (m?.contextWindow) claudeUsage.windows[model] = m.contextWindow
    if (src !== 'cc') { saveUsage(); return }
    const it = e.usage?.iterations?.at?.(-1) ?? e.usage ?? {}
    const tokens = (it.input_tokens ?? 0) + (it.cache_read_input_tokens ?? 0) + (it.cache_creation_input_tokens ?? 0) + (it.output_tokens ?? 0)
    const model = Object.keys(e.modelUsage ?? {}).sort((a, b) => (e.modelUsage[b].costUSD ?? 0) - (e.modelUsage[a].costUSD ?? 0))[0] ?? ''
    claudeUsage.ctx.cc = { tokens, model, session: e.session_id, at: Date.now() }
    saveUsage()
  }
}
let probing = false
async function probeClaudeUsage() {
  if (probing || ccProc) return
  probing = true
  try {
    const dir = join(LOG_DIR, 'probe'); mkdirSync(dir, { recursive: true })
    const proc = Bun.spawn([CLAUDE, '-p', 'Responde solo: ok', '--output-format', 'stream-json', '--verbose', '--model', 'haiku', '--strict-mcp-config', '--no-session-persistence'],
      { cwd: dir, stdout: 'pipe', stderr: 'ignore', stdin: 'ignore', windowsHide: true })
    const timer = setTimeout(() => { try { proc.kill() } catch {} }, 90_000)
    const out = await new Response(proc.stdout).text(); clearTimeout(timer)
    for (const l of out.split('\n')) usageFromLine(l, 'probe')
  } catch (e) { hubLog('[usage] ' + (e as Error).message) } finally { probing = false }
}
setInterval(() => { if (Date.now() - claudeUsage.at > 25 * 60_000) probeClaudeUsage() }, 5 * 60_000)
setTimeout(() => { if (Date.now() - claudeUsage.at > 10 * 60_000) probeClaudeUsage() }, 20_000)

// context of the glasses session (VisionClaude): last usage in its newest transcript
const VC_PROJECT = join(homedir(), '.claude', 'projects', join(DIR, '..').replace(/[^a-zA-Z0-9]/g, '-'))
function vcContext() {
  try {
    const files = readdirSync(VC_PROJECT).filter(f => f.endsWith('.jsonl')).map(f => ({ f, t: statSync(join(VC_PROJECT, f)).mtimeMs })).sort((a, b) => b.t - a.t)
    if (!files.length) return null
    const file = join(VC_PROJECT, files[0].f), size = statSync(file).size, len = Math.min(size, 400_000)
    const fd = openSync(file, 'r'), buf = Buffer.alloc(len); readSync(fd, buf, 0, len, size - len); closeSync(fd)
    const lines = buf.toString('utf8').split('\n').reverse()
    for (const l of lines) {
      if (!l.includes('"usage"') || !l.includes('"assistant"')) continue
      let e: any; try { e = JSON.parse(l) } catch { continue }
      const u = e.message?.usage; if (!u) continue
      return { tokens: (u.input_tokens ?? 0) + (u.cache_read_input_tokens ?? 0) + (u.cache_creation_input_tokens ?? 0) + (u.output_tokens ?? 0), model: e.message.model ?? '', at: files[0].t }
    }
  } catch {}
  return null
}
function usageForPage() {
  const win = (model: string) => claudeUsage.windows[model] ?? Object.entries(claudeUsage.windows).find(([m]) => model && m.startsWith(model.replace(/\[.*$/, '')))?.[1] ?? 1_000_000
  const ctx = (c: any) => c ? { ...c, window: win(c.model), pct: Math.min(100, Math.round(100 * c.tokens / win(c.model))) } : null
  return { fiveHour: claudeUsage.fiveHour, sevenDay: claudeUsage.sevenDay, at: claudeUsage.at, overage: claudeUsage.overage, probing,
    ctx: { cc: ctx(claudeUsage.ctx.cc), vc: ctx(vcContext()) } }
}

// ── JARVIS proxy ────────────────────────────────────────────────────────────
async function jarvisChat(text: string): Promise<Response> {
  try {
    const r = await fetch('http://127.0.0.1:3000/api/chat', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ text }), signal: AbortSignal.timeout(300_000) })
    return new Response(r.body, { status: r.status, headers: { 'content-type': r.headers.get('content-type') ?? 'text/event-stream', 'cache-control': 'no-store' } })
  } catch (e) {
    return Response.json({ error: 'JARVIS no responde: ' + String((e as Error).message) }, { status: 502 })
  }
}

// ── Life planner: habits, streaks, XP (stored only on this PC) ──────────────
const LIFE_DIR = join(DIR, 'data'); mkdirSync(LIFE_DIR, { recursive: true })
const LIFE_FILE = join(LIFE_DIR, 'life.json')
function loadLife(): Life {
  try { return JSON.parse(readFileSync(LIFE_FILE, 'utf8')) } catch {}
  const today = dayKey(), h = (id: string, name: string, icon: string, target = 1, unit = '', kind?: 'water'): Habit => ({ id, name, icon, target, unit, kind, created: today })
  return { name: '', log: {}, habits: [
    h('water', 'Beber agua', '💧', 8, 'vasos', 'water'), h('gym', 'Gimnasio', '💪'), h('read', 'Leer', '📖'),
    h('meditate', 'Meditar', '🧘'), h('sleep', 'Dormir 8 h', '🌙'), h('build', 'Avanzar un proyecto', '⚡'),
  ] }
}
let life = loadLife()
const saveLife = () => writeFileSync(LIFE_FILE, JSON.stringify(life, null, 1))
if (!existsSync(LIFE_FILE)) saveLife()
const lifeView = () => viewOf(life)
function lifeStep(id: string, delta: number, set?: number, day?: string) {
  const r = stepOn(life, id, delta, set, day); if (!r) return null
  saveLife()
  if (r.completed) event('hub', `hábito completado: ${r.habit.name}`)
  return { completed: r.completed, uncompleted: r.uncompleted }
}
// ── Conexiones (widgets) ──
let autoMarked = ''
integ.init(LIFE_DIR, {
  notify: (t: string, b: string, n?: string) => jarvisNotify(t, b, n || ""),
  event: (s, t, l) => event(s as any, t, l as any),
  markHabit: id => { const k = dayKey(); if (autoMarked === k) return; autoMarked = k; if (life.habits.some(h => h.id === id && !h.archived)) lifeStep(id, 0, 1) },   // once a day, so un-ticking by hand sticks
})
rides.init(join(DIR, 'data'), (s, txt, l) => event(s as any, txt, (l || 'info') as any))
sys.init(join(DIR, 'data'), (s, txt, l) => event(s as any, txt, (l || 'info') as any), run, ps, psLaunch)
mailx.init(join(DIR, 'data'), (s, txt, l) => event(s as any, txt, (l || 'info') as any))
banca.init(join(DIR, 'data'), CLAUDE, (s, txt, l) => event(s as any, txt, (l || 'info') as any))
ocio.init(join(DIR, 'data'), (s, txt, l) => event(s as any, txt, (l || 'info') as any))
latas.init(join(DIR, 'data'), CLAUDE, (s, txt, l) => event(s as any, txt, (l || 'info') as any), sys.findFfmpeg() || '')
phone.init(join(DIR, 'data'), (s, txt, l) => event(s as any, txt, (l || 'info') as any), {
  life: { state: () => life, step: lifeStep, habit: (b, id, day) => { const r = lifeHabit(life, b, id, day); if (!r.error) saveLife(); return r.error }, name: n => { lifeName(life, n); saveLife() } },
  latas, padel: ocio.padelPhone, notes: 'http://127.0.0.1:3000/api/notes',
})
ctl.init(join(DIR, 'data', 'control.json'), (s, txt, l) => event(s as any, txt, (l || 'info') as any), ps, sys.safe, sys.findFfmpeg())
// ── HTTP server (this PC only) ──────────────────────────────────────────────
const ALLOWED_HOSTS = new Set([`localhost:${PORT}`, `127.0.0.1:${PORT}`])
Bun.serve({
  port: PORT,
  hostname: '127.0.0.1',
  idleTimeout: 0,
  async fetch(req) {
    const url = new URL(req.url)
    if (!ALLOWED_HOSTS.has(req.headers.get('host') ?? '')) return new Response('forbidden', { status: 403 })

    if (url.pathname === '/' || url.pathname === '/index.html') {
      let token = ''
      try { token = readFileSync(join(VC_STATE, '.channel-token'), 'utf8').trim() } catch {}
      const html = readFileSync(join(DIR, 'hub.html'), 'utf8').replace('__HUB_KEY__', KEY).replace('__VC_TOKEN__', token)
      return new Response(html, { headers: { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' } })
    }
    const oauth = await integ.handleOAuth(url); if (oauth) return oauth
    const live = rides.handlePublic(url); if (live) return live
    // hub screens for the iPhone app (Sistemas…): plain UI, no data or keys inside; reached via VisionClaude /app/ui/<name>
    const um = url.pathname.match(/^\/ui\/(sistemas|trabajo|banca|ocio)$/)
    if (um) { const f = Bun.file(join(DIR, 'ui', um[1] + '.html')); if (await f.exists()) return new Response(f, { headers: { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' } }) }
    // bundled map library (Leaflet 1.9.4, BSD-2) for the Rutas tab
    const vm = url.pathname.match(/^\/vendor\/leaflet\/((?:images\/)?[\w.-]+\.(?:css|js|png))$/)
    if (vm) { const f = Bun.file(join(DIR, 'vendor', 'leaflet', vm[1])); if (await f.exists()) return new Response(f, { headers: { 'cache-control': 'max-age=86400' } }) }   // public live map, reached through VisionClaude's /live/<id>
    if (!url.pathname.startsWith('/api/')) return new Response('404', { status: 404 })
    // API: only the hub page (which knows the key) may call it — blocks other websites
    if (req.headers.get('x-hub-key') !== KEY) return Response.json({ error: 'forbidden' }, { status: 403 })

    const body: any = req.method === 'POST' && (req.headers.get('content-type') ?? '').includes('application/json') ? await req.json().catch(() => ({})) : {}
    const p = url.pathname

    const ir = await integ.handle(req, url, body); if (ir) return ir
    const rr = await rides.handle(req, url, body); if (rr) return rr
    const sr = await sys.handle(req, url, body); if (sr) return sr
    const cr = await ctl.handle(req, url, body); if (cr) return cr
    const mr = await mailx.handle(req, url, body); if (mr) return mr
    const br = await banca.handle(req, url, body); if (br) return br
    const orr = await ocio.handle(req, url, body); if (orr) return orr
    const lar = await latas.handle(req, url, body); if (lar) return lar
    // terminal renderer for the phone (xterm.js 5.5, MIT), fetched by the Sistemas page when a terminal opens
    const am = p.match(/^\/api\/uiasset\/(xterm\.js|xterm\.css|leaflet\.js|leaflet\.css)$/)   // + map library for Ocio › Rutas (Leaflet 1.9.4, BSD-2)
    if (am) return new Response(Bun.file(am[1].startsWith('leaflet') ? join(DIR, 'vendor', 'leaflet', am[1]) : join(DIR, 'ui', 'vendor', am[1])), { headers: { 'content-type': am[1].endsWith('.js') ? 'application/javascript' : 'text/css', 'cache-control': 'max-age=86400' } })
    // one website in detail (Sistemas › web): every check of the last 24 h, headers, TLS and Cloudflare traffic
    if (p === '/api/sites/detail') {
      const name = url.searchParams.get('name') || '', cfg = config.sites.find(x => x.name === name)
      if (!cfg) return Response.json({ error: 'No conozco esa web' }, { status: 404 })
      const i = sites[name] ?? { name, url: cfg.url, checks: [] }
      const cf = await integ.cfZoneDetail(new URL(cfg.url).hostname).catch((e: any) => ({ error: e.message }))
      return Response.json({ ...siteSummary(i), title: i.title, headers: i.headers, tlsIssuer: i.tlsIssuer, checks: i.checks.filter(c => c.ts > Date.now() - 86400_000).map(c => ({ ts: c.ts, ok: c.ok, ms: c.ms, status: c.status, error: c.error })), cf })
    }
    if (p === '/api/status') return Response.json({ ...(await fastStatus()), ui: uiCmd })
    // JARVIS (or anything local with the key) can switch what the HUD shows
    if (p === '/api/ui' && req.method === 'POST') {
      const view = String(body.view ?? '')
      if (!['hud', 'hoy', 'chat', 'svc', 'con', 'mail', 'cal', 'shop', 'cp', 'wa', 'rt'].includes(view)) return Response.json({ error: 'vista desconocida' }, { status: 400 })
      uiCmd = { seq: (uiCmd?.seq ?? 0) + 1, at: Date.now(), view, sec: String(body.sec ?? '').slice(0, 20), note: String(body.note ?? '').slice(0, 200) }
      event('JARVIS', `muestra ${view}${uiCmd.sec ? ' · ' + uiCmd.sec : ''}`)
      return Response.json({ ok: true })
    }
    if (p === '/api/life') return Response.json(lifeView())
    // Notes tab (Trabajo): JARVIS owns the list (data/notas.json), so voice and phone share the same notes
    if (p === '/api/notes' || ((p === '/api/notes/save' || p === '/api/notes/delete') && req.method === 'POST')) {
      const J = 'http://127.0.0.1:3000/api/notes', id = String(body.id ?? '')
      const jv = async (method: string, path: string, b?: unknown) => { const r = await fetch(J + path, { method, headers: { 'content-type': 'application/json' }, body: b ? JSON.stringify(b) : undefined, signal: AbortSignal.timeout(6000) }); return { status: r.status, j: await r.json().catch(() => ({})) as any } }
      try {
        if (id && !/^[\w-]{1,40}$/.test(id)) return Response.json({ error: 'nota no válida' }, { status: 400 })
        if (p === '/api/notes') { const r = await jv('GET', ''); return Response.json(r.j, { status: r.status }) }
        if (p === '/api/notes/delete') { if (!id) return Response.json({ error: 'falta la nota' }, { status: 400 }); const r = await jv('DELETE', '/' + id); return r.status === 200 || r.status === 404 ? Response.json({ ok: true }) : Response.json({ error: r.j.error || 'No se pudo borrar' }, { status: 500 }) }
        const title = String(body.title ?? '').trim().slice(0, 120), text = String(body.text ?? '').slice(0, 20000)
        if (!title) return Response.json({ error: 'La nota está vacía' }, { status: 400 })
        if (id) { const r = await jv('PUT', '/' + id, { title, text }); if (r.status !== 404) return Response.json(r.j, { status: r.status }) }   // deleted elsewhere meanwhile: keep the text as a new note
        if (body.retry) { const same = ((await jv('GET', '')).j.notes ?? []).find((n: any) => n.title === title && n.text === text.trim()); if (same) return Response.json({ note: same }) }   // the first try did arrive, only its answer got lost
        const r = await jv('POST', '', { title, text }); return Response.json(r.j, { status: r.status })
      } catch { return Response.json({ error: 'JARVIS no responde: las notas las guarda JARVIS' }, { status: 500 }) }
    }
    // habit history for the Health detail (gym-day counters): the last 400 days of the log
    if (p === '/api/life/history') return Response.json(lifeHistory(life))
    // the iPhone's own copy: it sends what was changed there and gets back what changed here
    if (p === '/api/local/sync' && req.method === 'POST') return phone.sync(body)
    // reload the hub after a code change: run-hub.cmd starts it again a few seconds later
    if (p === '/api/hub/reload' && req.method === 'POST') { setTimeout(() => process.exit(0), 300); return Response.json({ ok: true }) }
    if (p === '/api/life/step' && req.method === 'POST') {
      const r = lifeStep(String(body.id), Number(body.delta ?? 1), body.set === undefined ? undefined : Number(body.set))
      return r ? Response.json({ ...r, life: lifeView() }) : Response.json({ error: 'no existe' }, { status: 404 })
    }
    if (p === '/api/life/habit' && req.method === 'POST') {
      const r = lifeHabit(life, body, 'h' + Date.now().toString(36)); if (r.error) return Response.json({ error: r.error }, { status: 400 })
      saveLife(); return Response.json({ habit: r.habit, life: lifeView() })
    }
    if (p === '/api/life/name' && req.method === 'POST') { lifeName(life, body.name); saveLife(); return Response.json(lifeView()) }    if (p === '/api/sites') return Response.json({ sites: config.sites.map(s => sites[s.name] ?? { name: s.name, url: s.url, checks: [] }), links: config.links })
    if (p === '/api/sites/check' && req.method === 'POST') { await checkAllSites(); return Response.json({ ok: true }) }
    if (p === '/api/claude-usage/refresh' && req.method === 'POST') { await probeClaudeUsage(); return Response.json(usageForPage()) }
    if (p === '/api/credits/test-notify' && req.method === 'POST') {
      return Response.json(await jarvisNotify('Prueba del hub', 'Así te avisaré cuando se renueven tus créditos.'))
    }
    if (p === '/api/credits/refresh' && req.method === 'POST') { delete cache.credits; return Response.json({ ok: true }) }

    const svc = p.match(/^\/api\/service\/(jarvis|tunnel|visionclaude)\/(start|stop|restart|autostart)$/)
    if (svc && req.method === 'POST') {
      const id = svc[1] as ServiceId
      if (svc[2] === 'start') return Response.json(await startService(id))
      if (svc[2] === 'stop') return Response.json(await stopService(id))
      if (svc[2] === 'restart') { await stopService(id); await Bun.sleep(1500); return Response.json(await startService(id, 'reinicio')) }
      config.autostart[id] = !!body.value; saveConfig(); return Response.json({ ok: true })
    }
    if (p === '/api/start-all' && req.method === 'POST') {
      for (const id of ['tunnel', 'jarvis', 'visionclaude'] as ServiceId[]) await startService(id)
      return Response.json({ ok: true })
    }
    if ((p === '/api/service/visionclaude/visible' || p === '/api/service/visionclaude/hide') && req.method === 'POST') {
      const st = await serviceState('visionclaude')
      if (!st.pid) return Response.json({ error: 'VisionClaude no está en marcha' }, { status: 409 })
      const show = p.endsWith('visible')
      if (VC_TMUX && await vcInTmux()) {
        // open the tmux session in a console on this PC (closing that console leaves VisionClaude running)
        if (show) await psLaunch(`Start-Process -FilePath conhost.exe -ArgumentList 'wsl.exe','-e','tmux','attach','-t','${VC_TMUX_SESSION}' -WindowStyle Normal`)
        else await run(['wsl.exe', '-e', 'tmux', 'detach-client', '-s', VC_TMUX_SESSION], 10000)
        return Response.json({ ok: true })
      }
      vcWindow = { pid: st.pid, shown: show }
      return Response.json({ ok: (await vcConsole(st.pid, show ? 'show' : 'hide')) === 'ok' })
    }
    if (p === '/api/upload' && req.method === 'POST') {
      const form = await req.formData().catch(() => null)
      if (!form) return Response.json({ error: 'sin archivos' }, { status: 400 })
      mkdirSync(UPLOAD_DIR, { recursive: true })
      const saved: { name: string; path: string; size: number }[] = []
      for (const f of form.getAll('files')) {
        if (!(f instanceof File)) continue
        const safe = f.name.replace(/[^\w.\- ()\u00C0-\u017F]/g, '_').slice(-120) || 'archivo'
        const dest = join(UPLOAD_DIR, `${Date.now()}-${safe}`)
        await Bun.write(dest, f)
        saved.push({ name: f.name, path: dest, size: f.size })
      }
      return Response.json({ files: saved })
    }
    // ── Dictado dentro de la app de Windows: audio grabado → texto (ElevenLabs Scribe, misma clave que la voz de las gafas) ──
    if (p === '/api/stt' && req.method === 'POST') {
      const key = readEnvFile(join(VC_STATE, '.env')).ELEVENLABS_API_KEY
      if (!key) return Response.json({ error: 'Falta la clave de ElevenLabs (la de la voz de las gafas)' }, { status: 400 })
      const audio = await req.arrayBuffer()
      if (!audio.byteLength || audio.byteLength > 25e6) return Response.json({ error: 'Grabación vacía o demasiado larga' }, { status: 400 })
      const fd = new FormData()
      fd.append('model_id', 'scribe_v1')
      const lang = url.searchParams.get('lang'); if (lang === 'es' || lang === 'en') fd.append('language_code', lang)
      fd.append('file', new Blob([audio], { type: req.headers.get('content-type') || 'audio/webm' }), 'dictado.webm')
      try {
        const r = await fetch('https://api.elevenlabs.io/v1/speech-to-text', { method: 'POST', headers: { 'xi-api-key': key }, body: fd, signal: AbortSignal.timeout(60000) })
        const j: any = await r.json().catch(() => ({}))
        if (!r.ok) return Response.json({ error: j?.detail?.message || j?.detail || `ElevenLabs respondió ${r.status}` }, { status: 502 })
        return Response.json({ text: String(j.text ?? '').trim() })
      } catch (e) { return Response.json({ error: 'No pude conectar con ElevenLabs' }, { status: 502 }) }
    }
    // ── Vincular móvil (QR de un solo uso, lo crea JARVIS) y dispositivos vinculados ──
    if (p === '/api/pair/new' && req.method === 'POST') {
      try {
        const r = await fetch('http://127.0.0.1:3000/api/pair/create', { method: 'POST', signal: AbortSignal.timeout(5000) })
        const j: any = await r.json()
        if (!r.ok) return Response.json({ error: j.error || 'JARVIS no pudo crear el código' }, { status: 502 })
        const svg = await QRCode.toString(j.url, { type: 'svg', margin: 1, errorCorrectionLevel: 'M', color: { dark: '#1a0804', light: '#ffe6d8' } })
        event('hub', 'código QR para vincular un móvil creado')
        return Response.json({ svg, expires: j.expires })
      } catch { return Response.json({ error: 'JARVIS está apagado: enciéndelo para vincular el móvil' }, { status: 502 }) }
    }
    if (p === '/api/devices' || (p === '/api/devices/revoke' && req.method === 'POST')) {
      try {
        const r = await fetch('http://127.0.0.1:3000' + p, { method: req.method, headers: { 'content-type': 'application/json' }, body: req.method === 'POST' ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(5000) })
        if (p.endsWith('revoke')) event('hub', body.all ? 'todos los móviles desvinculados' : 'móvil desvinculado')
        return Response.json(await r.json(), { status: r.status })
      } catch { return Response.json({ error: 'JARVIS está apagado' }, { status: 502 }) }
    }
    if (p === '/api/window/close' && req.method === 'POST') {
      // closes only the hub's own Chrome window (it has its own profile); the hub keeps running
      setTimeout(() => ps(`Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object { $_.CommandLine -like '*${CHROME_PROFILE.replace(/'/g, "''")}*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }`), 300)
      return Response.json({ ok: true })
    }
    if (p === '/api/shutdown' && req.method === 'POST') {
      event('hub', body.all ? 'apagando todo' : 'apagando el hub')
      if (body.all) for (const id of ['visionclaude', 'jarvis', 'tunnel'] as ServiceId[]) await stopService(id)
      writeFileSync(join(DIR, '.stop'), '1') // tells run-hub.cmd not to restart the hub
      setTimeout(async () => {
        await ps(`Get-CimInstance Win32_Process -Filter "Name='chrome.exe'" | Where-Object { $_.CommandLine -like '*${CHROME_PROFILE.replace(/'/g, "''")}*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }`)
        process.exit(0)
      }, 500)
      return Response.json({ ok: true })
    }
    if (p === '/api/jarvis/window' && req.method === 'POST') {
      await psLaunch(`Start-Process powershell -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',${q('"' + join(JARVIS_DIR, 'tools', 'abrir-ventana.ps1') + '"')} -WindowStyle Hidden`)
      return Response.json({ ok: true })
    }
    if (p === '/api/jarvis/chat' && req.method === 'POST') return jarvisChat(String(body.text ?? ''))
    if (p === '/api/jarvis/call' && req.method === 'POST') {
      event('jarvis', 'llamada pedida desde el hub')
      return jarvisChat('Llámame ahora por teléfono, por favor. (Lo pido desde el hub del PC.)')
    }
    if (p === '/api/jarvis/reset' && req.method === 'POST') {
      const r = await probe('http://127.0.0.1:3000/api/reset', 5000, { method: 'POST' })
      return Response.json({ ok: r.ok })
    }
    if (p === '/api/jarvis/events') {
      try {
        const r = await fetch('http://127.0.0.1:3000/api/events')
        return new Response(r.body, { headers: { 'content-type': 'text/event-stream', 'cache-control': 'no-store' } })
      } catch { return new Response('', { status: 502 }) }
    }
    if (p === '/api/claude-code' && req.method === 'POST') return claudeCodeStream(String(body.text ?? ''), body.sessionId || undefined, String(body.cwd || config.claudeCodeDir))
    if (p === '/api/claude-code/stop' && req.method === 'POST') { try { ccProc?.kill() } catch {}; ccProc = null; return Response.json({ ok: true }) }
    if (p === '/api/config') return Response.json({ claudeCodeDir: config.claudeCodeDir, autostart: config.autostart, configFile: CONFIG_FILE })
    if (p === '/api/config/claude-dir' && req.method === 'POST') { if (existsSync(String(body.dir))) { config.claudeCodeDir = String(body.dir); saveConfig(); return Response.json({ ok: true }) } return Response.json({ error: 'Esa carpeta no existe' }, { status: 400 }) }
    const lg = p.match(/^\/api\/logs\/(jarvis|tunnel|hub)$/)
    if (lg) return Response.json({ files: LOG_FILES[lg[1]].map(f => ({ name: f, text: tail(join(LOG_DIR, f)) })) })

    return Response.json({ error: 'not found' }, { status: 404 })
  },
})

hubLog(`ATRIO HUB en http://localhost:${PORT}`)
event('hub', 'hub iniciado')
checkAllSites().catch(e => hubLog(`sites: ${e}`))
setInterval(() => { config = { ...config, ...loadConfig() }; checkAllSites().catch(e => hubLog(`sites: ${e}`)) }, 60_000)
setTimeout(() => { watchdog(); setInterval(watchdog, 30_000) }, 3000)

function openWindow() {
  const appExe = join(VC_DIR, 'app', 'dist', 'ATRIO-win32-x64', 'ATRIO.exe')   // the Windows app, if built
  if (existsSync(appExe)) { Bun.spawn([appExe], { stdout: 'ignore', stderr: 'ignore' }); return }
  if (!CHROME) return
  Bun.spawn([CHROME, `--user-data-dir=${CHROME_PROFILE}`, '--no-first-run', '--no-default-browser-check', `--app=http://localhost:${PORT}/`, '--start-fullscreen'], { stdout: 'ignore', stderr: 'ignore' })
}
if (process.argv.includes('--open')) openWindow()
