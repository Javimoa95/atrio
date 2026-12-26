#!/usr/bin/env bun
/**
 * VisionClaude Channel for Claude Code.
 *
 * Bridges an iOS app (camera + voice + Meta Ray-Ban glasses) into a running
 * Claude Code session via the MCP channel contract. Messages from the phone
 * arrive over WebSocket/HTTP and are pushed as channel notifications. Claude
 * replies via the reply tool, which forwards back to the iOS app.
 *
 * Supports:
 *  - Text messages (voice transcriptions)
 *  - Image uploads (camera frames, glasses frames)
 *  - Voice + image combo (describe what I see)
 *  - File attachments
 *  - ElevenLabs TTS for voice responses
 */

import { Server } from '@modelcontextprotocol/sdk/server/index.js'
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js'
import {
  ListToolsRequestSchema,
  CallToolRequestSchema,
} from '@modelcontextprotocol/sdk/types.js'
import { readFileSync, writeFileSync, mkdirSync, statSync, copyFileSync, existsSync, statfsSync } from 'fs'
import { homedir, networkInterfaces, cpus, totalmem, freemem, uptime as osUptime, hostname } from 'os'
import { join, extname, basename } from 'path'
import type { ServerWebSocket } from 'bun'

// ── Config ──────────────────────────────────────────────────────────────────
const PORT = Number(process.env.VISIONCLAUDE_PORT ?? 18790)
const STATE_DIR = join(homedir(), '.claude', 'channels', 'visionclaude')
const INBOX_DIR = join(STATE_DIR, 'inbox')    // images from phone
const OUTBOX_DIR = join(STATE_DIR, 'outbox')  // files from Claude
const ENV_FILE = join(STATE_DIR, '.env')

// Load .env for ElevenLabs key
try {
  for (const line of readFileSync(ENV_FILE, 'utf8').split('\n')) {
    const m = line.replace(/\r$/, "").match(/^(\w+)=(.*)$/)
    if (m && process.env[m[1]] === undefined) process.env[m[1]] = m[2].trim()
  }
} catch {}

let ELEVENLABS_KEY = process.env.ELEVENLABS_API_KEY ?? ''
const ELEVENLABS_VOICE = process.env.ELEVENLABS_VOICE_ID ?? 'XB0fDUnXU5powFXDhCwa' // Charlotte
const ELEVENLABS_MODEL = 'eleven_flash_v2_5'

// ── Auth ──────────────────────────────────────────────────────────────────
// Generate a random token on first run, save it, reuse on restarts
function loadOrCreateToken(): string {
  const tokenFile = join(STATE_DIR, '.channel-token')
  try {
    const existing = readFileSync(tokenFile, 'utf8').trim()
    if (existing.length >= 16) return existing
  } catch {}
  // Generate a 32-char hex token
  const token = Array.from(crypto.getRandomValues(new Uint8Array(16)))
    .map(b => b.toString(16).padStart(2, '0'))
    .join('')
  mkdirSync(STATE_DIR, { recursive: true })
  writeFileSync(tokenFile, token, { mode: 0o600 })
  return token
}
const CHANNEL_TOKEN = process.env.VISIONCLAUDE_TOKEN ?? loadOrCreateToken()

// The master token can be replaced on disk ("Desvincular todos" in the hub): re-read it when the file changes.
// Each iPhone linked with a QR gets its own key instead (JARVIS writes its SHA-256 to app-devices.json); removing it unlinks that phone.
const TOKEN_FILE = join(STATE_DIR, '.channel-token')
const DEVICES_FILE = join(STATE_DIR, 'app-devices.json')
let master = { mtime: -1, token: CHANNEL_TOKEN }
let devices = { mtime: -1, hashes: new Set<string>() }
function masterToken(): string {
  if (process.env.VISIONCLAUDE_TOKEN) return CHANNEL_TOKEN
  try {
    const m = statSync(TOKEN_FILE).mtimeMs
    if (m !== master.mtime) { const t = readFileSync(TOKEN_FILE, 'utf8').trim(); if (t.length >= 16) master = { mtime: m, token: t } }
  } catch {}
  return master.token
}
function deviceHashes(): Set<string> {
  try {
    const m = statSync(DEVICES_FILE).mtimeMs
    if (m !== devices.mtime) devices = { mtime: m, hashes: new Set(Object.keys(JSON.parse(readFileSync(DEVICES_FILE, 'utf8') || '{}'))) }
  } catch { devices = { mtime: -1, hashes: new Set() } }
  return devices.hashes
}
function tokenOk(t: string | null): boolean {
  if (!t) return false
  if (t === masterToken()) return true
  if (!/^[a-f0-9]{64}$/.test(t)) return false
  return deviceHashes().has(new Bun.CryptoHasher('sha256').update(t).digest('hex'))
}

// A request is from this PC only if its socket is loopback and it didn't come through a tunnel/proxy.
// (The Host header can be faked by anyone, so it is not used.)
function isLocalRequest(req: Request, server: { requestIP(r: Request): { address: string } | null }): boolean {
  const ip = server.requestIP(req)?.address ?? ''
  const loopback = ip === '127.0.0.1' || ip === '::1' || ip === '::ffff:127.0.0.1'
  const viaTunnel = req.headers.has('cf-connecting-ip') || req.headers.has('x-forwarded-for') || req.headers.has('cf-ray')
  return loopback && !viaTunnel
}

// ── Extra phone routes, read from hub/phone-routes.json (reloaded when the file changes, so new hub
// features don't need this server restarted). DENY always wins, whatever the file says.
const PHONE_ROUTES = join(import.meta.dir, '..', 'hub', 'phone-routes.json')
const PHONE_DENY = [
  /^\/claude/, /^\/cc\//, /^\/shutdown/, /^\/quit/, /^\/window/, /^\/ui$/, /^\/service\/visionclaude\/(start|stop|restart|visible|hide)/,
  /^\/service\/tunnel\/stop/, /^\/service\/jarvis\/stop/, /^\/wa(\/|$)/, /^\/integrations\/(save|disconnect|toggle)/,
  /^\/pair/, /^\/devices/, /key/i, /token/i, /secret/i,
]
let phoneRoutes = { at: 0, get: [] as RegExp[], post: [] as RegExp[] }
function extraRouteOk(method: string, sub: string): boolean {
  if (PHONE_DENY.some(r => r.test(sub))) return false
  try {
    const m = statSync(PHONE_ROUTES).mtimeMs
    if (m !== phoneRoutes.at) {
      const j = JSON.parse(readFileSync(PHONE_ROUTES, 'utf8'))
      const rx = (a: unknown) => (Array.isArray(a) ? a : []).filter(x => typeof x === 'string' && x.startsWith('^') && x.endsWith('$')).map(x => new RegExp(x))
      phoneRoutes = { at: m, get: rx(j.get), post: rx(j.post) }
    }
  } catch { return false }
  return (method === 'GET' ? phoneRoutes.get : method === 'POST' ? phoneRoutes.post : []).some(r => r.test(sub))
}

function checkAuth(req: Request): boolean {
  // Check Authorization header: "Bearer <token>"
  const authHeader = req.headers.get('authorization')
  if (authHeader?.startsWith('Bearer ') && tokenOk(authHeader.slice(7).trim())) return true
  // Check query param: ?token=<token>
  const url = new URL(req.url)
  if (tokenOk(url.searchParams.get('token'))) return true
  return false
}

function unauthorized(): Response {
  return Response.json(
    { error: 'unauthorized', hint: 'Set the channel token in iOS app Settings → Channel Token' },
    { status: 401 }
  )
}

// ── Types ───────────────────────────────────────────────────────────────────
type WireOut =
  | { type: 'reply'; id: string; text: string; audio_url?: string }
  | { type: 'status'; status: string }
  | { type: 'thinking'; text: string }

const clients = new Set<ServerWebSocket<unknown>>()

// ── Hub: which client a reply goes to ───────────────────────────────────────
// 'app' = iPhone app (glasses/phone), 'hub' = the PC hub page. Replies go to the
// kind of client that sent the latest message, so hub chats aren't spoken on the glasses.
type ClientKind = 'app' | 'hub'
const clientKind = new WeakMap<object, ClientKind>()
let lastSourceKind: ClientKind = 'app'
let lastAppMessageAt = 0
let lastGlassesFrameAt = 0
const startedAt = Date.now()
function sendTo(kind: ClientKind, m: WireOut): number {
  const data = JSON.stringify(m)
  let n = 0
  for (const ws of clients) {
    if (ws.readyState === 1 && (clientKind.get(ws) ?? 'app') === kind) { ws.send(data); n++ }
  }
  return n
}
let seq = 0

// Activity log (last 50 messages)
type ActivityEntry = { ts: string; direction: 'in' | 'out'; source: string; text: string; hasImage?: boolean }
const activityLog: ActivityEntry[] = []
function logActivity(entry: ActivityEntry) {
  activityLog.unshift(entry)
  if (activityLog.length > 50) activityLog.length = 50
}

function nextId() { return `vc${Date.now()}-${++seq}` }

function broadcast(m: WireOut) {
  const data = JSON.stringify(m)
  for (const ws of clients) if (ws.readyState === 1) ws.send(data)
}

function log(msg: string) {
  process.stderr.write(`[visionclaude] ${msg}\n`)
}

// ── ElevenLabs TTS ──────────────────────────────────────────────────────────
async function generateTTS(text: string): Promise<string | undefined> {
  if (!ELEVENLABS_KEY) return undefined
  try {
    const resp = await fetch(
      `https://api.elevenlabs.io/v1/text-to-speech/${ELEVENLABS_VOICE}`,
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'xi-api-key': ELEVENLABS_KEY,
        },
        body: JSON.stringify({
          text: text.slice(0, 2000),
          model_id: ELEVENLABS_MODEL,
          voice_settings: { stability: 0.5, similarity_boost: 0.75 },
        }),
      }
    )
    if (!resp.ok) {
      log(`TTS error: ${resp.status}`)
      return undefined
    }
    mkdirSync(OUTBOX_DIR, { recursive: true })
    const buf = Buffer.from(await resp.arrayBuffer())
    const name = `tts-${Date.now()}.mp3`
    writeFileSync(join(OUTBOX_DIR, name), buf)
    return `/files/${name}`
  } catch (e) {
    log(`TTS error: ${e}`)
    return undefined
  }
}

// ── MCP Channel Server ──────────────────────────────────────────────────────
const mcp = new Server(
  { name: 'visionclaude', version: '1.0.0' },
  {
    capabilities: {
      tools: {},
      experimental: { 'claude/channel': {} },
    },
    instructions: [
      'VisionClaude bridges an iOS app with camera, voice, and Meta Ray-Ban glasses.',
      '',
      'Messages arrive as <channel source="visionclaude" ...>.',
      'If the tag has a file_path attribute, Read that file — it is an image from the phone camera or glasses.',
      '',
      'IMPORTANT VISION INSTRUCTIONS:',
      '- When an image is attached, ALWAYS describe what you see with high specificity.',
      '- Read all visible text exactly (signs, screens, labels, brands, prices).',
      '- Use proper nouns: "silver MacBook Pro" not "a laptop", "iPhone 15 Pro" not "a phone".',
      '- Note spatial relationships: "to the left of", "behind the", "on top of".',
      '- Be conversational — the user is wearing glasses or holding a phone, speak naturally.',
      '',
      'Reply ONLY through the reply tool — your transcript output never reaches the iOS app.',
      'Keep replies concise (1-3 sentences) for voice responses unless asked for detail.',
      'LANGUAGE: the user speaks Spanish (Spain). Always reply in Spanish, even if the mode instructions are in English.',
      'Write replies as natural spoken Spanish (they are read aloud): no markdown, lists or emojis.',
      `The iOS app connects via WebSocket at ws://localhost:${PORT}/ws.`,
      '',
      'JARVIS: the user has a personal assistant called JARVIS running on this PC. JARVIS can phone the user,',
      'send WhatsApp messages, manage the calendar and reminders, and remembers the user. When the user mentions',
      'JARVIS or asks for one of those things (e.g. "tell Jarvis to call me", "remind me…"), use the ask_jarvis tool',
      'with the request in plain words, then tell the user what JARVIS answered via the reply tool.',
      '',
      'PC HUB: messages with source="hub" are typed by the user on the full-screen hub on this PC, not spoken.',
      'For those, reply in the language the user wrote in; the reply is shown as text (not read aloud), so it may be',
      'longer and use simple markdown (**bold**, `code`, short lists). Still reply only through the reply tool.',
    ].join('\n'),
  },
)

// ── JARVIS bridge ───────────────────────────────────────────────────────────
// JARVIS listens on 127.0.0.1 and trusts requests from this PC, so no login is needed.
const JARVIS_URL = process.env.JARVIS_URL ?? 'http://localhost:3000'
async function askJarvis(text: string): Promise<string> {
  if (!text.trim()) return 'No request given for JARVIS.'
  let resp: Response
  try {
    resp = await fetch(`${JARVIS_URL}/api/chat`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ text }),
      signal: AbortSignal.timeout(180_000),
    })
  } catch (e) {
    return `JARVIS is not reachable at ${JARVIS_URL} (${e}). It may not be running: start Documents\\JARVIS\\Iniciar-JARVIS.cmd on the PC.`
  }
  if (!resp.ok) return `JARVIS returned HTTP ${resp.status}: ${(await resp.text()).slice(0, 300)}`
  // JARVIS streams server-sent events: data: {"type":"text","text":...} … {"type":"done"} / {"type":"error"}
  const raw = await resp.text()
  let out = ''
  for (const line of raw.split('\n')) {
    if (!line.startsWith('data: ')) continue
    try {
      const ev = JSON.parse(line.slice(6))
      if (ev.type === 'text' && typeof ev.text === 'string') out += ev.text
      else if (ev.type === 'error') out += `\n[JARVIS error: ${ev.error}]`
    } catch {}
  }
  log(`⇄ jarvis: ${text.slice(0, 60)} → ${out.slice(0, 60)}`)
  return out.trim() || 'JARVIS finished without a text answer.'
}

// ── Tools: reply + reply_with_voice ─────────────────────────────────────────
mcp.setRequestHandler(ListToolsRequestSchema, async () => ({
  tools: [
    {
      name: 'reply',
      description: 'Send a text reply to the VisionClaude iOS app. If ElevenLabs is configured, TTS audio is generated automatically.',
      inputSchema: {
        type: 'object',
        properties: {
          text: { type: 'string', description: 'The reply text' },
          reply_to: { type: 'string', description: 'Message ID to reply to (optional)' },
          files: { type: 'array', items: { type: 'string' }, description: 'File paths to attach' },
        },
        required: ['text'],
      },
    },
    {
      name: 'ask_jarvis',
      description: 'Send a request to JARVIS, the user\'s personal assistant on this PC (it can call the user\'s phone, send WhatsApp, use the calendar, set reminders). Returns JARVIS\'s answer.',
      inputSchema: {
        type: 'object',
        properties: {
          text: { type: 'string', description: 'The request for JARVIS, in plain words (e.g. "Call me now", "Remind me at 6pm to buy milk")' },
        },
        required: ['text'],
      },
    },
    {
      name: 'edit_message',
      description: 'Edit a previously sent reply.',
      inputSchema: {
        type: 'object',
        properties: {
          message_id: { type: 'string' },
          text: { type: 'string' },
        },
        required: ['message_id', 'text'],
      },
    },
  ],
}))

mcp.setRequestHandler(CallToolRequestSchema, async req => {
  const args = (req.params.arguments ?? {}) as Record<string, unknown>
  try {
    switch (req.params.name) {
      case 'reply': {
        const text = args.text as string
        const id = nextId()

        // Generate TTS audio in parallel (not for the hub: it shows text on the PC screen)
        const toKind = lastSourceKind
        const audioPromise = toKind === 'hub' ? Promise.resolve(undefined) : generateTTS(text)

        // Handle file attachments
        const files = (args.files as string[] | undefined) ?? []
        if (files[0]) {
          mkdirSync(OUTBOX_DIR, { recursive: true })
          const ext = extname(files[0]).toLowerCase()
          const out = `${Date.now()}-${Math.random().toString(36).slice(2, 8)}${ext}`
          copyFileSync(files[0], join(OUTBOX_DIR, out))
        }

        const audioUrl = await audioPromise
        const replyMsg: WireOut = { type: 'reply', id, text, audio_url: audioUrl }
        if (sendTo(toKind, replyMsg) === 0) broadcast(replyMsg)
        logActivity({ ts: new Date().toISOString(), direction: 'out', source: toKind === 'hub' ? 'claude→hub' : 'claude', text: text.slice(0, 100) })
        log(`→ reply: ${text.slice(0, 80)}${text.length > 80 ? '...' : ''}`)

        return { content: [{ type: 'text', text: `sent ${id}${audioUrl ? ' (with audio)' : ''}` }] }
      }

      case 'ask_jarvis': {
        const answer = await askJarvis(String(args.text ?? ''))
        logActivity({ ts: new Date().toISOString(), direction: 'out', source: 'jarvis', text: answer.slice(0, 100) })
        return { content: [{ type: 'text', text: answer }] }
      }

      case 'edit_message': {
        broadcast({ type: 'reply', id: args.message_id as string, text: args.text as string })
        return { content: [{ type: 'text', text: 'ok' }] }
      }

      default:
        return { content: [{ type: 'text', text: `unknown: ${req.params.name}` }], isError: true }
    }
  } catch (err) {
    return {
      content: [{ type: 'text', text: `${req.params.name}: ${err instanceof Error ? err.message : err}` }],
      isError: true,
    }
  }
})

// Connect MCP over stdio
await mcp.connect(new StdioServerTransport())

// ── Deliver messages from iOS to Claude ─────────────────────────────────────
function deliver(
  id: string,
  text: string,
  source: 'iphone' | 'rayban' | 'hub',
  image?: { path: string; name: string }
): void {
  lastSourceKind = source === 'hub' ? 'hub' : 'app'
  if (source !== 'hub') lastAppMessageAt = Date.now()
  if (source === 'rayban' && image) lastGlassesFrameAt = Date.now()
  logActivity({ ts: new Date().toISOString(), direction: 'in', source, text: (text || '(foto)').slice(0, 100), hasImage: !!image })
  void mcp.notification({
    method: 'notifications/claude/channel',
    params: {
      content: text || (image ? `(image from ${source})` : '(empty)'),
      meta: {
        chat_id: source,
        message_id: id,
        user: source === 'hub' ? 'pc-hub' : 'phone',
        source,
        ts: new Date().toISOString(),
        ...(image ? { file_path: image.path } : {}),
      },
    },
  })
  log(`← ${source}: ${text.slice(0, 60)}${image ? ` [+image: ${image.name}]` : ''}`)
}

// ── Hub status ──────────────────────────────────────────────────────────────
const HUB_CONFIG_FILE = join(STATE_DIR, 'hub-config.json')
type HubConfig = {
  sites: { name: string; url: string }[]
  weather: { name: string; lat: number; lon: number }
}
const DEFAULT_HUB_CONFIG: HubConfig = {
  sites: [
    { name: 'example.org', url: 'https://example.org' },
    { name: 'example.com', url: 'https://example.com' },
    { name: 'shop.example.com', url: 'https://shop.example.com' },
    { name: 'origen.example.com', url: 'https://origen.example.com/health' },
  ],
  weather: { name: 'Madrid', lat: 40.4168, lon: -3.7038 },
}
function hubConfig(): HubConfig {
  try {
    const c = JSON.parse(readFileSync(HUB_CONFIG_FILE, 'utf8'))
    return { sites: c.sites ?? DEFAULT_HUB_CONFIG.sites, weather: c.weather ?? DEFAULT_HUB_CONFIG.weather }
  } catch {
    try { mkdirSync(STATE_DIR, { recursive: true }); writeFileSync(HUB_CONFIG_FILE, JSON.stringify(DEFAULT_HUB_CONFIG, null, 2)) } catch {}
    return DEFAULT_HUB_CONFIG
  }
}

async function probe(url: string, timeoutMs = 8000, init: RequestInit = {}) {
  const t = performance.now()
  try {
    const r = await fetch(url, { redirect: 'manual', signal: AbortSignal.timeout(timeoutMs), ...init })
    const ms = Math.round(performance.now() - t)
    return { ok: r.status < 400, status: r.status, ms, location: r.headers.get('location') ?? undefined, res: r }
  } catch (e) {
    return { ok: false, status: 0, ms: Math.round(performance.now() - t), error: String((e as Error)?.message ?? e).slice(0, 80), res: undefined }
  }
}

const hubCache: Record<string, { at: number; data: unknown }> = {}
async function cached<T>(key: string, maxAgeMs: number, fn: () => Promise<T>): Promise<T> {
  const c = hubCache[key]
  if (c && Date.now() - c.at < maxAgeMs) return c.data as T
  const data = await fn()
  hubCache[key] = { at: Date.now(), data }
  return data
}

let prevCpu = cpus().map(c => c.times)
function cpuPercent(): number {
  const now = cpus().map(c => c.times)
  let idle = 0, total = 0
  now.forEach((t, i) => {
    const p = prevCpu[i] ?? t
    const d = (k: keyof typeof t) => t[k] - p[k]
    idle += d('idle'); total += d('user') + d('nice') + d('sys') + d('idle') + d('irq')
  })
  prevCpu = now
  return total > 0 ? Math.round(100 * (1 - idle / total)) : 0
}

async function hubStatus() {
  const cfg = hubConfig()
  const [jarvis, tunnel, sites, weather] = await Promise.all([
    (async () => {
      const p = await probe(`${JARVIS_URL}/api/system`, 3000)
      let data: unknown = null
      if (p.ok && p.res) { try { data = await p.res.json() } catch {} }
      return { ok: p.ok, ms: p.ms, error: p.error, data }
    })(),
    cached('tunnel', 20_000, async () => {
      const base = process.env.VISIONCLAUDE_PUBLIC_URL ?? 'https://origen.example.com'
      const p = await probe(`${base}/health`, 6000)
      return { url: base, ok: p.ok, ms: p.ms, status: p.status, error: p.error }
    }),
    cached('sites', 60_000, () => Promise.all(cfg.sites.map(async s => {
      const p = await probe(s.url, 8000, { headers: { 'user-agent': 'VisionClaude-Hub/1.0' } })
      return { name: s.name, url: s.url, ok: p.ok, status: p.status, ms: p.ms, location: p.location, error: p.error, checkedAt: Date.now() }
    }))),
    cached('weather', 10 * 60_000, async () => {
      const w = cfg.weather
      try {
        const r = await fetch(`https://api.open-meteo.com/v1/forecast?latitude=${w.lat}&longitude=${w.lon}` +
          `&current=temperature_2m,apparent_temperature,weather_code,wind_speed_10m,relative_humidity_2m,is_day` +
          `&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,sunrise,sunset&timezone=auto&forecast_days=4`,
          { signal: AbortSignal.timeout(8000) })
        return { name: w.name, ...(await r.json()) }
      } catch (e) { return { name: w.name, error: String(e) } }
    }),
  ])
  let disk: { total: number; free: number } | null = null
  try { const f = statfsSync(process.platform === 'win32' ? 'C:\\' : '/'); disk = { total: f.blocks * f.bsize, free: f.bavail * f.bsize } } catch {}
  let appClients = 0, hubClients = 0
  for (const ws of clients) if (ws.readyState === 1) (clientKind.get(ws) === 'hub' ? hubClients++ : appClients++)
  return {
    now: Date.now(),
    visionclaude: {
      uptime: Math.round((Date.now() - startedAt) / 1000),
      appClients, hubClients,
      tts: !!ELEVENLABS_KEY,
      lastAppMessageAt: lastAppMessageAt || null,
      lastGlassesFrameAt: lastGlassesFrameAt || null,
      activity: activityLog.slice(0, 14),
    },
    tunnel, jarvis, sites, weather,
    pc: { host: hostname(), cpu: cpuPercent(), cores: cpus().length, memTotal: totalmem(), memFree: freemem(), uptime: Math.round(osUptime()), disk },
  }
}

// ── HTTP + WebSocket Server ─────────────────────────────────────────────────
function mime(ext: string) {
  const m: Record<string, string> = {
    '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png',
    '.gif': 'image/gif', '.webp': 'image/webp', '.mp3': 'audio/mpeg',
    '.mp4': 'video/mp4', '.pdf': 'application/pdf', '.txt': 'text/plain',
  }
  return m[ext] ?? 'application/octet-stream'
}

Bun.serve({
  port: PORT,
  hostname: '0.0.0.0',  // allow LAN connections from phone
  async fetch(req, server) {
    const url = new URL(req.url)

    // ── WebSocket upgrade ───────────────────────────────────────────────
    if (url.pathname === '/ws') {
      if (!checkAuth(req)) return unauthorized()
      const kind: ClientKind = url.searchParams.get('client') === 'hub' && isLocalRequest(req, server) ? 'hub' : 'app'
      if (server.upgrade(req, { data: { kind } })) return
      return new Response('upgrade failed', { status: 400 })
    }

    // ── Health check (no auth — just a ping) ─────────────────────────
    if (url.pathname === '/health') {
      return Response.json({
        status: 'ok',
        mode: 'channel',
        clients: clients.size,
        tts: !!ELEVENLABS_KEY,
        auth: 'required',
      })
    }

    // ── Local IP endpoint ─────────────────────────────────────────────
    if (url.pathname === '/local-ip') {
      if (!isLocalRequest(req, server)) return Response.json({ error: 'local only' }, { status: 403 })
      const nets = networkInterfaces()
      const ips: string[] = []
      const virtual: string[] = []
      for (const name of Object.keys(nets)) {
        const isVirtual = /vEthernet|WSL|Hyper-V|VirtualBox|VMware|docker|Loopback|Tailscale/i.test(name)
        for (const net of nets[name] ?? []) {
          if (net.family === 'IPv4' && !net.internal) (isVirtual ? virtual : ips).push(net.address)
        }
      }
      return Response.json({ ips: [...ips, ...virtual], preferred: ips[0] ?? virtual[0] ?? 'unknown', remote: process.env.VISIONCLAUDE_PUBLIC_URL ?? null })
    }

    // ── Token endpoint (localhost only — so user can grab it) ────────
    if (url.pathname === '/token') {
      if (!isLocalRequest(req, server)) {
        return Response.json({ error: 'token only available from localhost' }, { status: 403 })
      }
      return Response.json({ token: masterToken() })
    }

    // ── Serve files (TTS audio, attachments) ────────────────────────────
    if (url.pathname.startsWith('/files/')) {
      if (!checkAuth(req)) return unauthorized()
      const f = url.pathname.slice(7)
      if (f.includes('..') || f.includes('/')) return new Response('bad', { status: 400 })
      try {
        return new Response(readFileSync(join(OUTBOX_DIR, f)), {
          headers: {
            'content-type': mime(extname(f).toLowerCase()),
            'access-control-allow-origin': '*',
          },
        })
      } catch {
        return new Response('404', { status: 404 })
      }
    }

    // ── Auth-protected endpoints ────────────────────────────────────────
    if (['/upload', '/message', '/files/'].some(p => url.pathname.startsWith(p)) && !checkAuth(req)) {
      return unauthorized()
    }

    // ── Image upload from iOS app ───────────────────────────────────────
    if (url.pathname === '/upload' && req.method === 'POST') {
      return (async () => {
        const form = await req.formData()
        const id = String(form.get('id') ?? nextId())
        const text = String(form.get('text') ?? '')
        const source = (String(form.get('source') ?? 'iphone')) as 'iphone' | 'rayban'
        const f = form.get('image') ?? form.get('file')

        let image: { path: string; name: string } | undefined
        if (f instanceof File && f.size > 0) {
          mkdirSync(INBOX_DIR, { recursive: true })
          const ext = extname(f.name).toLowerCase() || '.jpg'
          const path = join(INBOX_DIR, `${Date.now()}-${source}${ext}`)
          writeFileSync(path, Buffer.from(await f.arrayBuffer()))
          image = { path, name: f.name }
          log(`📷 saved ${source} image: ${path} (${(f.size / 1024).toFixed(0)}KB)`)
        }

        deliver(id, text, source, image)
        return new Response(null, { status: 204 })
      })()
    }

    // ── Text-only message via POST ──────────────────────────────────────
    if (url.pathname === '/message' && req.method === 'POST') {
      return (async () => {
        const body = await req.json() as { text?: string; source?: string; id?: string }
        const id = body.id ?? nextId()
        const source = (body.source ?? 'iphone') as 'iphone' | 'rayban'
        const text = body.text ?? ''
        deliver(id, text, source)
        logActivity({ ts: new Date().toISOString(), direction: 'in', source, text: text.slice(0, 100) })
        return Response.json({ ok: true, id, delivered_to: clients.size, clients: clients.size })
      })()
    }

    // ── Activity log ─────────────────────────────────────────────────────
    if (url.pathname === '/activity') {
      if (!checkAuth(req)) return unauthorized()
      return Response.json({ activity: activityLog })
    }

    // ── Send iMessage/SMS via AppleScript ──────────────────────────────
    if (url.pathname === '/send-sms' && req.method === 'POST') {
      if (!checkAuth(req)) return unauthorized()
      try {
        const body = await req.json() as { phone?: string; message?: string }
        if (!body.phone || !body.message) {
          return Response.json({ error: 'missing phone or message' }, { status: 400 })
        }
        // Support both phone numbers and email addresses (Apple ID)
        const recipient = body.phone.includes('@')
          ? body.phone.trim()  // email — use as-is
          : body.phone.replace(/[^0-9+]/g, '')  // phone — strip non-numeric
        const msg = body.message.replace(/\\/g, '\\\\').replace(/"/g, '\\"') // escape for AppleScript
        const script = `
          tell application "Messages"
            set targetService to 1st service whose service type = iMessage
            set targetBuddy to buddy "${recipient}" of targetService
            send "${msg}" to targetBuddy
          end tell
        `
        const proc = Bun.spawn(['osascript', '-e', script], { stderr: 'pipe', stdout: 'pipe' })
        const exitCode = await proc.exited
        if (exitCode === 0) {
          logActivity({ ts: new Date().toISOString(), direction: 'out', source: 'imessage', text: `→ ${recipient}: ${body.message.slice(0, 60)}` })
          return Response.json({ ok: true, method: 'imessage' })
        } else {
          const stderr = await new Response(proc.stderr).text()
          return Response.json({ ok: false, error: stderr.trim() || 'AppleScript failed' }, { status: 500 })
        }
      } catch (e) {
        return Response.json({ error: String(e) }, { status: 500 })
      }
    }

    // ── CORS preflight ──────────────────────────────────────────────────
    if (req.method === 'OPTIONS') {
      return new Response(null, {
        headers: {
          'access-control-allow-origin': '*',
          'access-control-allow-methods': 'GET, POST, OPTIONS',
          'access-control-allow-headers': 'content-type',
        },
      })
    }

    // ── Save ElevenLabs key ─────────────────────────────────────────────
    if (url.pathname === '/config/tts' && req.method === 'POST') {
      if (!checkAuth(req)) return unauthorized()
      try {
        const body = await req.json() as { key?: string }
        if (!body.key) return Response.json({ error: 'missing key' }, { status: 400 })
        mkdirSync(STATE_DIR, { recursive: true })
        // Read existing .env, update or add ELEVENLABS_API_KEY
        let envContent = ''
        try { envContent = readFileSync(ENV_FILE, 'utf8') } catch {}
        if (envContent.includes('ELEVENLABS_API_KEY=')) {
          envContent = envContent.replace(/ELEVENLABS_API_KEY=.*/, `ELEVENLABS_API_KEY=${body.key}`)
        } else {
          envContent += `\nELEVENLABS_API_KEY=${body.key}`
        }
        writeFileSync(ENV_FILE, envContent.trim() + '\n')
        // Update in-memory key immediately — no restart needed
        ELEVENLABS_KEY = body.key
        process.env.ELEVENLABS_API_KEY = body.key
        log(`🎙 ElevenLabs key updated (live, no restart needed)`)
        return Response.json({ ok: true, applied: true })
      } catch (e) {
        return Response.json({ error: String(e) }, { status: 500 })
      }
    }

    // ── Public live map for "Rutas" (shared by WhatsApp link). No token: the unguessable id is the secret; read-only.
    if (req.method === 'GET' && /^\/live\/[a-f0-9]{32}(\/data)?$/.test(url.pathname)) {
      try {
        const r = await fetch('http://127.0.0.1:18800' + url.pathname, { signal: AbortSignal.timeout(10000) })
        return new Response(await r.text(), { status: r.status, headers: { 'content-type': r.headers.get('content-type') || 'text/plain', 'cache-control': 'no-store', 'x-robots-tag': 'noindex', 'referrer-policy': 'no-referrer' } })
      } catch { return new Response('ATRIO no responde ahora mismo', { status: 502 }) }
    }
    // ── iPhone app (ATRIO tabs). Token required; an allowlist of hub routes passes through ──
    // Left out on purpose: Claude Code chat, hub shutdown, and anything that would cut the app's own path
    // (stopping/restarting VisionClaude — this server — or stopping the tunnel).
    if (url.pathname.startsWith('/app/')) {
      if (!checkAuth(req)) return unauthorized()
      const sub = url.pathname.slice('/app'.length)
      // hub screens for the app (Sistemas…): UI only; their data calls come back through this same allowlist
      const ui = req.method === 'GET' && sub.match(/^\/ui\/(sistemas|trabajo|banca|ocio)$/)
      if (ui) {
        try {
          const r = await fetch('http://127.0.0.1:18800/ui/' + ui[1], { signal: AbortSignal.timeout(10000) })
          return new Response(await r.text(), { status: r.status, headers: { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store', 'x-robots-tag': 'noindex', 'referrer-policy': 'no-referrer', 'x-frame-options': 'DENY' } })
        } catch { return new Response('El hub del PC no responde', { status: 502 }) }
      }
      const svc = sub.match(/^\/service\/(jarvis|tunnel)\/(start|stop|restart|autostart)$/) || sub.match(/^\/service\/(visionclaude)\/(autostart)$/)
      const ok = (req.method === 'GET' && (['/life', '/status', '/sites', '/mail', '/mail/msg', '/mail/counts', '/calendar', '/shops', '/shop', '/tickets', '/reinstall', '/cp/overview', '/cp/votes'].includes(sub) || /^\/logs\/(jarvis|tunnel|hub)$/.test(sub) || /^\/cp\/tickets\/\d+$/.test(sub)))
        || (req.method === 'POST' && (['/life/step', '/life/habit', '/life/name', '/sites/check', '/claude-usage/refresh', '/credits/refresh', '/start-all', '/jarvis/call'].includes(sub)
          || (!!svc && !(svc[1] === 'tunnel' && svc[2] === 'stop'))
          || /^\/cp\/tickets\/\d+$/.test(sub)))
      // Rutas (RUTAS-API.md): rides, stats, routes, contacts for the live-location picker, and live links
      const rideOk = (req.method === 'GET' && (['/rides', '/rides/stats', '/rides/routes', '/rides/heat', '/rides/contacts'].includes(sub) || /^\/rides\/[A-Za-z0-9-]{1,64}(\/gpx)?$/.test(sub)))
        || (req.method === 'POST' && (sub === '/rides' || sub === '/live/start' || /^\/rides\/[A-Za-z0-9-]{1,64}\/(edit|delete)$/.test(sub) || /^\/rides\/route\/[a-f0-9]{12}\/name$/.test(sub) || /^\/live\/[a-f0-9]{32}\/(point|stop)$/.test(sub)))
      if (!ok && !rideOk && !extraRouteOk(req.method, sub)) return Response.json({ error: 'not available' }, { status: 404 })
      const postBody = req.method === 'POST' ? await req.json().catch(() => ({})) : undefined
      // Mi tienda tickets from the phone: answer / close / reopen / returns only
      if (req.method === 'POST' && sub.startsWith('/cp/') && !['reply', 'close', 'reopen', 'return_approve', 'return_deny'].includes(postBody?.action)) return Response.json({ error: 'not available' }, { status: 404 })
      try {
        const key = readFileSync(join(import.meta.dir, '..', 'hub', '.hub-key'), 'utf8').trim()
        const r = await fetch(`http://127.0.0.1:18800/api${sub}${req.method === 'GET' ? (() => { const q = new URLSearchParams(url.search); q.delete('token'); const t = q.toString(); return t ? '?' + t : '' })() : ''}`, {
          method: req.method, headers: { 'x-hub-key': key, 'content-type': 'application/json' },
          body: postBody !== undefined ? JSON.stringify(postBody) : undefined,
          signal: AbortSignal.timeout(sub === '/files/get' ? 900000 : sub === '/claude-usage/refresh' || sub === '/jarvis/call' || sub === '/sys/speed' || sub === '/sys/net/scan' ? 120000 : sub.startsWith('/files/') ? 600000 : 30000),
        })
        if (sub === '/jarvis/call') {   // the hub streams JARVIS's answer; collect it into one reply
          let reply = ''
          for (const line of (await r.text()).split('\n')) if (line.startsWith('data:')) { try { const ev = JSON.parse(line.slice(5)); if (ev.type === 'text' && ev.text) reply += ev.text; else if (ev.type === 'error') reply ||= ev.error || '' } catch {} }
          return Response.json(r.ok ? { ok: true, reply: reply.trim() } : { error: 'JARVIS no pudo llamar' }, { status: r.ok ? 200 : 502 })
        }
        const ct = r.headers.get('content-type') || 'application/json'
        if (!/json|text\/plain/.test(ct) || r.headers.get('content-disposition')) {   // images, downloads: stream as-is
          const h: Record<string, string> = { 'content-type': ct, 'cache-control': 'no-store' }
          for (const k of ['content-length', 'content-disposition']) { const v = r.headers.get(k); if (v) h[k] = v }
          return new Response(r.body, { status: r.status, headers: h })
        }
        let text = await r.text()
        if (sub === '/status' && r.ok) { try { const j = JSON.parse(text); if (j.vc) delete j.vc.activity; text = JSON.stringify(j) } catch {} }   // glasses chat stays on the PC
        return new Response(text, { status: r.status, headers: { 'content-type': r.headers.get('content-type') || 'application/json', 'cache-control': 'no-store' } })
      } catch { return Response.json({ error: 'El hub del PC no responde' }, { status: 502 }) }
    }
    // ── PC hub (this PC only) ───────────────────────────────────────────
    // The hub is its own program now (ATRIO HUB, port 18800)
    if (url.pathname === '/hub' || url.pathname === '/hub/') {
      return Response.redirect('http://localhost:18800/', 302)
    }
    if (url.pathname === '/hub/api/vc') {
      if (!isLocalRequest(req, server)) return new Response('forbidden', { status: 403 })
      let appClients = 0, hubClients = 0
      for (const ws of clients) if (ws.readyState === 1) (clientKind.get(ws) === 'hub' ? hubClients++ : appClients++)
      return Response.json({
        uptime: Math.round((Date.now() - startedAt) / 1000), appClients, hubClients, tts: !!ELEVENLABS_KEY,
        lastAppMessageAt: lastAppMessageAt || null, lastGlassesFrameAt: lastGlassesFrameAt || null, activity: activityLog.slice(0, 20),
      })
    }
    if (url.pathname === '/hub/api/status') {
      if (!isLocalRequest(req, server)) return new Response('forbidden', { status: 403 })
      return Response.json(await hubStatus(), { headers: { 'cache-control': 'no-store' } })
    }

    // ── Root: show status page ──────────────────────────────────────────
    if (url.pathname === '/') {
      try {
        const html = readFileSync(join(import.meta.dir, 'status.html'), 'utf8')
        return new Response(html, {
          headers: { 'content-type': 'text/html; charset=utf-8' },
        })
      } catch {
        return new Response('Status page not found', { status: 500 })
      }
    }

    return new Response('404', { status: 404 })
  },

  websocket: {
    open: ws => {
      clients.add(ws)
      clientKind.set(ws, ((ws.data as { kind?: ClientKind } | undefined)?.kind) ?? 'app')
      log(`📱 client connected (${clients.size} total)`)
      ws.send(JSON.stringify({ type: 'status', status: 'connected' }))
    },
    close: ws => {
      clients.delete(ws)
      log(`📱 client disconnected (${clients.size} total)`)
    },
    message: (ws, raw) => {
      try {
        const msg = JSON.parse(String(raw)) as {
          id?: string
          text?: string
          source?: string
          image?: string  // base64
        }
        const id = msg.id ?? nextId()
        const source = (clientKind.get(ws) === 'hub' ? 'hub' : (msg.source ?? 'iphone')) as 'iphone' | 'rayban' | 'hub'

        // If image is included as base64, save to disk
        let image: { path: string; name: string } | undefined
        if (msg.image) {
          mkdirSync(INBOX_DIR, { recursive: true })
          const buf = Buffer.from(msg.image, 'base64')
          const path = join(INBOX_DIR, `${Date.now()}-${source}.jpg`)
          writeFileSync(path, buf)
          image = { path, name: `${source}-frame.jpg` }
          log(`📷 saved ${source} frame via WS (${(buf.length / 1024).toFixed(0)}KB)`)
        }

        if (msg.text?.trim() || image) {
          deliver(id, msg.text?.trim() ?? '', source, image)
        }
      } catch (e) {
        log(`WS parse error: ${e}`)
      }
    },
  },
})

log(`🚀 VisionClaude channel running on http://0.0.0.0:${PORT}`)
log(`   WebSocket: ws://localhost:${PORT}/ws`)
log(`   Health:    http://localhost:${PORT}/health`)
log(`   Upload:    POST http://localhost:${PORT}/upload`)
log(`   TTS:       ${ELEVENLABS_KEY ? '✅ ElevenLabs configured' : '❌ No ElevenLabs key'}`)
log(``)
log(`   🔐 Channel Token: ${CHANNEL_TOKEN}`)
log(`   Dashboard:  http://localhost:${PORT}`)
log(`   Enter token in iOS app → Settings → Channel Token`)

// Auto-open dashboard in the default browser when possible. The macOS `open`
// command isn't available on Windows, and an unavailable opener must not stop
// the channel server from staying alive.
const dashboardUrl = `http://localhost:${PORT}/hub`
const chromeExe = ['C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe', 'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe']
  .find(p => existsSync(p))
const openCommand = true // the separate ATRIO HUB opens itself; don't open a window from here
  ? ['cmd.exe', '/c', 'rem']
  : process.platform === 'win32'
  ? (chromeExe ? [chromeExe, `--app=${dashboardUrl}`, '--start-fullscreen'] : ['cmd.exe', '/c', 'start', '', dashboardUrl])
  : process.platform === 'darwin'
    ? ['open', dashboardUrl]
    : ['xdg-open', dashboardUrl]

try {
  Bun.spawn(openCommand, { stdout: 'ignore', stderr: 'ignore' })
} catch {
  log(`   Open dashboard manually at ${dashboardUrl}`)
}
