// ATRIO · Ocio hub: Películas (Jellyfin on this PC), Música (Spotify), Pádel, Estudio de edición.
//
//  - Películas plays the user's OWN files from Videos\Películas and Videos\Series through Jellyfin (localhost:8096).
//    The Jellyfin key stays here; video goes phone ⇄ VisionClaude /app/jf/… ⇄ hub ⇄ Jellyfin (HLS), and the
//    hub strips the key from every playlist it passes on.
//  - Música reuses the Spotify sign-in JARVIS already has (reads its token file, never changes it).
//  - Pádel is read-only: clubs from OpenStreetMap, weather from Open-Meteo, the user's own match log.
//    Booking is always done by the user in Playtomic or the club's site.
//  - Estudio: clips the user sends from the phone → silence cut (ffmpeg) + subtitles (OpenAI transcription
//    with the user's own key from JARVIS) → a finished MP4 in Videos\ATRIO Estudio.
import { readFileSync, writeFileSync, existsSync, mkdirSync, readdirSync, statSync, renameSync, unlinkSync } from 'node:fs'
import { join, extname, basename } from 'node:path'
import { homedir } from 'node:os'
import { randomBytes } from 'node:crypto'
import { takeUpload } from './banca'
import { HOME, OVERPASS, clubsFrom, clubsQuery, clubsView, padelSave, weatherFrom, weatherUrl } from './padel-core'

let DIR = '', event: (src: string, txt: string, lvl?: string) => void = () => {}
const JARVIS = join(homedir(), 'Documents', 'JARVIS')
const STUDIO = join(homedir(), 'Videos', 'ATRIO Estudio')
const rj = (f: string, d: any) => { try { return JSON.parse(readFileSync(join(DIR, f), 'utf8')) } catch { return d } }
const wj = (f: string, v: any) => writeFileSync(join(DIR, f), JSON.stringify(v))
const J = (x: any, s = 200) => Response.json(x, { status: s })
const E = (m: string, s = 400) => J({ error: m }, s)
function jenv(k: string) { try { return readFileSync(join(JARVIS, '.env'), 'utf8').match(new RegExp('^' + k + '=(.*)$', 'm'))?.[1]?.trim().replace(/^["']|["']$/g, '') || '' } catch { return '' } }

export function init(dataDir: string, ev: typeof event) {
  DIR = join(dataDir, 'ocio'); event = ev
  mkdirSync(DIR, { recursive: true }); try { mkdirSync(join(STUDIO, 'Originales'), { recursive: true }); mkdirSync(join(STUDIO, 'Listos'), { recursive: true }) } catch {}
}

const lyr = new Map<string, any>()
let meId = ''
// ── Spotify ──────────────────────────────────────────────────────────────────
let sp = { access: '', exp: 0 }
async function spToken() {
  if (sp.access && sp.exp - 60e3 > Date.now()) return sp.access
  const id = jenv('SPOTIFY_CLIENT_ID'), sec = jenv('SPOTIFY_CLIENT_SECRET')
  let rt = ''; try { rt = JSON.parse(readFileSync(join(JARVIS, 'data', 'spotify-token.json'), 'utf8')).refresh_token } catch {}
  if (!id || !sec || !rt) throw new Error('Spotify no está conectado en JARVIS')
  const r = await fetch('https://accounts.spotify.com/api/token', { method: 'POST', headers: { authorization: 'Basic ' + Buffer.from(`${id}:${sec}`).toString('base64'), 'content-type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams({ grant_type: 'refresh_token', refresh_token: rt }), signal: AbortSignal.timeout(15000) })
  const j: any = await r.json(); if (!r.ok) throw new Error('Spotify: ' + (j.error_description || j.error || r.status))
  sp = { access: j.access_token, exp: Date.now() + (j.expires_in || 3600) * 1000 }; return sp.access
}
async function spot(method: string, path: string, body?: any) {
  const r = await fetch('https://api.spotify.com/v1' + path, { method, headers: { authorization: 'Bearer ' + await spToken(), 'content-type': 'application/json' }, body: body ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(15000) })
  if (r.status === 204 || r.status === 202) return null
  const t = await r.text(); let j: any = null; try { j = JSON.parse(t) } catch {}
  if (!r.ok) { const m = j?.error?.message || t.slice(0, 120); throw new Error(/NO_ACTIVE_DEVICE|No active device/i.test(m) || r.status === 404 ? 'Abre Spotify en algún dispositivo (móvil, PC…) y vuelve a intentarlo' : /premium/i.test(m) ? 'Controlar la música necesita Spotify Premium' : 'Spotify: ' + m) }
  return j
}
// Spotify only plays on a device that is awake. Prefer the active one, then the iPhone, then anything listed.
async function pickDevice(waitMs = 0): Promise<string | null> {
  const until = Date.now() + waitMs
  for (;;) {
    const d: any[] = (await spot('GET', '/me/player/devices').catch(() => null))?.devices || []
    const pick = d.find(x => x.is_active) || d.find(x => x.type === 'Smartphone') || d.find(x => !x.is_restricted)
    if (pick) return pick.id
    if (Date.now() >= until) return null
    await Bun.sleep(1500)
  }
}
const img = (a: any[] | null | undefined, i = 1) => { const L = a || []; return (L[i] || L[0])?.url || null }
const track = (t: any) => t && t.id && ({ id: t.id, uri: t.uri, name: t.name, artists: (t.artists || []).map((a: any) => a.name).join(', '), artistId: t.artists?.[0]?.id, album: t.album?.name, albumId: t.album?.id, art: img(t.album?.images, 1), artL: img(t.album?.images, 0), artS: img(t.album?.images, 2), ms: t.duration_ms, url: t.external_urls?.spotify, explicit: !!t.explicit })
const libCache: Record<string, { at: number; v: any }> = {}
async function cached(k: string, ttl: number, fn: () => Promise<any>) { const c = libCache[k]; if (c && Date.now() - c.at < ttl) return c.v; const v = await fn(); libCache[k] = { at: Date.now(), v }; return v }

// ── Jellyfin ─────────────────────────────────────────────────────────────────
const JF = 'http://127.0.0.1:8096'
type JfCfg = { k?: string; user?: string; userName?: string }
const jfc = (): JfCfg => rj('jellyfin.json', {})
const jfAuth = () => `MediaBrowser Client="ATRIO", Device="ATRIO hub", DeviceId="origen-hub", Version="1.0", Token="${jfc().k || ''}"`
async function jf(path: string, init: any = {}) {
  const r = await fetch(JF + path, { ...init, headers: { authorization: jfAuth(), 'content-type': 'application/json', ...(init.headers || {}) }, signal: AbortSignal.timeout(init.timeout || 20000) })
  if (!r.ok) throw new Error(r.status === 401 ? 'La clave de Jellyfin no es válida' : `Jellyfin (${r.status})`)
  const t = await r.text(); try { return JSON.parse(t) } catch { return t }
}
async function jfStatus() {
  try {
    const r = await fetch(JF + '/System/Info/Public', { signal: AbortSignal.timeout(4000) }); if (!r.ok) return { state: r.status === 503 ? 'starting' : 'down' }
    const i: any = await r.json(); return { state: !i.StartupWizardCompleted ? 'wizard' : jfc().k ? 'ready' : 'nokey', version: i.Version, name: i.ServerName }
  } catch { return { state: 'down' } }
}
const FIELDS = 'Overview,Genres,ProductionYear,RunTimeTicks,UserData,CommunityRating,OfficialRating,ChildCount,RecursiveItemCount,SeriesName,ParentIndexNumber,IndexNumber,PrimaryImageAspectRatio,MediaStreams'
// audio/subtitle tracks: key = language code (+ "-la" for Latin American Spanish), so a choice carries across episodes
const trackKey = (s: any) => { const l = String(s.Language || 'und').toLowerCase().slice(0, 3); return l === 'spa' && /latin|lat\.?\s*am|419/i.test(s.Title || '') ? 'spa-la' : l }
const trackList = (st: any[]) => ({
  audio: st.filter((s) => s.Type === 'Audio').map((s) => ({ i: s.Index, key: trackKey(s), def: !!s.IsDefault, title: s.Title || '' })),
  subs: st.filter((s) => s.Type === 'Subtitle' && !/sign|song|karaoke/i.test(s.Title || '')).map((s) => ({ i: s.Index, key: trackKey(s), forced: !!s.IsForced, title: s.Title || '' })),
})
const item = (x: any) => x && ({
  id: x.Id, name: x.Name, type: x.Type, year: x.ProductionYear, overview: x.Overview, genres: x.Genres, rating: x.CommunityRating, cert: x.OfficialRating,
  min: x.RunTimeTicks ? Math.round(x.RunTimeTicks / 6e8) : null, played: !!x.UserData?.Played, fav: !!x.UserData?.IsFavorite, pct: x.UserData?.PlayedPercentage || 0, pos: x.UserData?.PlaybackPositionTicks ? x.UserData.PlaybackPositionTicks / 1e7 : 0,
  series: x.SeriesName, seriesId: x.SeriesId, season: x.ParentIndexNumber, ep: x.IndexNumber, count: x.ChildCount, unplayed: x.UserData?.UnplayedItemCount,
  backdrop: (x.BackdropImageTags || []).length ? x.Id : (x.ParentBackdropItemId || null), thumb: x.ImageTags?.Thumb ? x.Id : null, hasPrimary: !!x.ImageTags?.Primary,
})
// Quality steps for watching away from home. The iPhone starts on the first one listed and moves up or down by itself
// with the connection; Jellyfin only converts the step that is being watched (NVENC, about 11x real time).
type Rung = { id: string; h: number; v: number; a: number }
const RUNGS: Rung[] = [{ id: 'm', h: 720, v: 3_000_000, a: 128_000 }, { id: 'l', h: 480, v: 1_200_000, a: 96_000 }, { id: 'h', h: 1080, v: 7_000_000, a: 192_000 }]
/** Steps that make sense for this file; none = send the original (already light, or HDR, whose colours would come out wrong). */
function rungsFor(it: any): Rung[] {
  const v = (it?.MediaStreams || []).find((s: any) => s.Type === 'Video'), rate = Number(it?.MediaSources?.[0]?.Bitrate) || Number(v?.BitRate) || 0
  if (!v || !rate || rate < 2_500_000 || (v.VideoRange && v.VideoRange !== 'SDR')) return []
  const wide = Math.max(v.Height || 0, Math.round((v.Width || 0) * 9 / 16))   // a 1920x800 film counts as 1080
  return RUNGS.filter(r => r.v < rate * .95 && r.h <= wide * 1.1)
}
const rungDevice = (id: string) => 'origen-phone-' + id
async function ladder(id: string, q: URLSearchParams, rungs: Rung[], at: number): Promise<string> {
  const ps = q.get('PlaySessionId')!
  const parts = await Promise.all(rungs.map(async r => {
    const p = new URLSearchParams(q)
    for (const [k, v] of Object.entries({ PlaySessionId: ps + r.id, DeviceId: rungDevice(r.id), VideoCodec: 'h264', VideoBitrate: r.v, AudioBitrate: r.a, MaxStreamingBitrate: r.v + r.a, MaxHeight: r.h, MaxWidth: Math.round(r.h * 16 / 9), SegmentLength: 3 })) p.set(k, String(v))
    const x = await fetch(`${JF}/videos/${id}/master.m3u8?${p}`, { headers: { authorization: jfAuth() }, signal: AbortSignal.timeout(20000) }); if (!x.ok) throw new Error('Jellyfin ' + x.status)
    const l = (await x.text()).split('\n').map(z => z.trim()), i = l.findIndex(z => z.startsWith('#EXT-X-STREAM-INF')); if (i < 0 || !l[i + 1]) throw new Error('Jellyfin: lista vacía')
    return { media: l.filter(z => z.startsWith('#EXT-X-MEDIA:')), inf: l[i].replace(/([:,])BANDWIDTH=\d+/, `$1BANDWIDTH=${Math.round((r.v + r.a) * 1.25)}`), uri: l[i + 1] }
  }))
  return ['#EXTM3U', '#EXT-X-VERSION:7', '#EXT-X-INDEPENDENT-SEGMENTS', ...startTag(at), ...parts[0].media, ...parts.flatMap(p => [p.inf, p.uri]), ''].join('\n')
}
/** Resuming: the iPhone loads straight from here instead of loading the beginning first. */
// Only the step being watched keeps converting: several at once slow each other (and every skip) a lot.
const conv = new Map<string, { dev: string; at: number; n: number }>()   // Jellyfin play session -> last piece asked for
const stopConv = (ps: string, dev: string) => { conv.delete(ps); jf(`/Videos/ActiveEncodings?deviceId=${dev}&playSessionId=${ps}`, { method: 'DELETE' }).catch(() => {}) }
function newFilm(ps: string) { for (const [k, c] of conv) if (k.slice(0, -1) !== ps && Date.now() - c.at > 15_000) stopConv(k, c.dev) }
function pieceAsked(ps: string, dev: string) {
  if (!dev.startsWith('origen-phone-') || !/^[a-z0-9]{7,21}$/i.test(ps)) return
  const now = Date.now(), c = conv.get(ps) || { dev, at: 0, n: 0 }; c.n = now - c.at < 60_000 ? c.n + 1 : 1; c.at = now; conv.set(ps, c)
  if (c.n >= 3) for (const [k, o] of conv) if (k !== ps && k.slice(0, -1) === ps.slice(0, -1) && now - o.at > 4_000) stopConv(k, o.dev)
}
const startTag = (at: number) => at > 1 ? [`#EXT-X-START:TIME-OFFSET=${at},PRECISE=YES`] : []
function rewritePlaylist(txt: string, vt: string) {
  const fix = (u: string) => { if (/^https?:/i.test(u)) return u; const [path, q = ''] = u.split('?'); const s = new URLSearchParams(q); s.delete('api_key'); s.delete('ApiKey'); s.set('vt', vt); s.set('token', vt); return path + '?' + s.toString() }
  return txt.split('\n').map(l => { const t = l.trim(); if (!t) return l; if (t.startsWith('#')) return l.replace(/URI="([^"]+)"/g, (_, u) => `URI="${fix(u)}"`); return fix(t) }).join('\n')
}

// ── Pádel ────────────────────────────────────────────────────────────────────
async function overpass(q: string) {
  for (const h of OVERPASS) {
    try { const r = await fetch(h, { method: 'POST', body: new URLSearchParams({ data: q }), headers: { 'user-agent': 'ATRIO-hub/1.0 (uso personal)' }, signal: AbortSignal.timeout(35000) }); if (!r.ok) continue; const t = await r.text(); if (t.startsWith('{')) return JSON.parse(t) } catch {}
  }
  throw new Error('OpenStreetMap no responde ahora mismo')
}
async function clubs(at: { lat: number; lon: number }, force = false) {
  const key = `${at.lat.toFixed(2)},${at.lon.toFixed(2)}`, c = rj('clubs.json', {})
  if (!force && c[key] && Date.now() - c[key].at < 7 * 864e5) return c[key].list
  const list = clubsFrom(await overpass(clubsQuery(at)), at)
  c[key] = { at: Date.now(), list }; wj('clubs.json', c); return list
}
async function weather(at: { lat: number; lon: number }) {
  const r = await fetch(weatherUrl(at), { signal: AbortSignal.timeout(15000) })
  return weatherFrom(await r.json())
}

/** For the iPhone's own copy (phone.ts). */
const HOMEKEY = `${HOME.lat.toFixed(2)},${HOME.lon.toFixed(2)}`
export const padelPhone = {
  state() { const d = rj('padel.json', {}), c = rj('clubs.json', {})[HOMEKEY]; return { data: { matches: d.matches || [], fav: d.fav || [], clubs: d.clubs || [] }, clubs: c?.list || [], clubsAt: c?.at || 0 } },
  save(body: any, id: string) { wj('padel.json', padelSave(rj('padel.json', { matches: [], fav: [], clubs: [] }), body, id)) },
  clubs(list: any[], at: number) { const c = rj('clubs.json', {}); if ((c[HOMEKEY]?.at || 0) < at) { c[HOMEKEY] = { at, list }; wj('clubs.json', c) } },
}

// ── Estudio ──────────────────────────────────────────────────────────────────
const FFMPEG = Bun.which('ffmpeg') || 'ffmpeg', FFPROBE = Bun.which('ffprobe') || 'ffprobe'
type Job = { id: string; name: string; src: string; out?: string; status: 'cola' | 'analizando' | 'cortando' | 'subtitulando' | 'listo' | 'error'; pct: number; error?: string; opts: any; at: number; dur?: number; outDur?: number; cuts?: number; srt?: string }
let jobs: Job[] = []
const saveJobs = () => wj('studio.json', jobs.slice(0, 60))
let running = false
async function sh(args: string[], ms = 3600e3) {
  const p = Bun.spawn(args, { stdout: 'pipe', stderr: 'pipe', stdin: 'ignore', windowsHide: true }); const tm = setTimeout(() => { try { p.kill() } catch {} }, ms)
  const [o, e, c] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]); clearTimeout(tm); return { out: o, err: e, code: c }
}
const srtTime = (s: number) => { const ms = Math.max(0, Math.round(s * 1000)); const h = Math.floor(ms / 3600e3), m = Math.floor(ms / 60e3) % 60, ss = Math.floor(ms / 1000) % 60; return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:${String(ss).padStart(2, '0')},${String(ms % 1000).padStart(3, '0')}` }
async function runJobs() {
  if (running) return; running = true
  try {
    for (let j = jobs.find(x => x.status === 'cola'); j; j = jobs.find(x => x.status === 'cola')) {
      const set = (s: Job['status'], pct: number) => { j!.status = s; j!.pct = pct; saveJobs() }
      try {
        const work = join(DIR, 'work', j.id); mkdirSync(work, { recursive: true })
        set('analizando', 5)
        const pr = JSON.parse((await sh([FFPROBE, '-v', 'error', '-print_format', 'json', '-show_format', '-show_streams', j.src], 60000)).out || '{}')
        const dur = +pr.format?.duration || 0, v = (pr.streams || []).find((s: any) => s.codec_type === 'video'), hasA = (pr.streams || []).some((s: any) => s.codec_type === 'audio')
        if (!dur || !v) throw new Error('No parece un vídeo válido'); j.dur = dur
        // 1) keep only the parts with sound (silence = quieter than -35 dB for 0.6 s), with a small margin
        let keep: [number, number][] = [[0, dur]]
        if (j.opts.cut && hasA) {
          const r = await sh([FFMPEG, '-hide_banner', '-i', j.src, '-af', `silencedetect=noise=${j.opts.noise || -35}dB:d=${j.opts.gap || 0.6}`, '-f', 'null', '-'], 1800e3)
          const sil: [number, number][] = []; let st: number | null = null
          for (const l of r.err.split('\n')) { const a = l.match(/silence_start: ([\d.]+)/), b = l.match(/silence_end: ([\d.]+)/); if (a) st = +a[1]; if (b && st != null) { sil.push([st, +b[1]]); st = null } }
          if (st != null) sil.push([st, dur])
          const pad = 0.15; keep = []; let cur = 0
          for (const [a, b] of sil) { if (a - cur > 0.25) keep.push([Math.max(0, cur - (cur ? pad : 0)), Math.min(dur, a + pad)]); cur = b }
          if (dur - cur > 0.25) keep.push([Math.max(0, cur - pad), dur])
          if (!keep.length) keep = [[0, dur]]
        }
        j.cuts = keep.length
        set('cortando', 20)
        const vert = j.opts.format === 'vertical', W = vert ? 1080 : null
        const cut = join(work, 'cut.mp4')
        const parts = keep.map(([a, b], i) => `[0:v]trim=${a.toFixed(3)}:${b.toFixed(3)},setpts=PTS-STARTPTS[v${i}];` + (hasA ? `[0:a]atrim=${a.toFixed(3)}:${b.toFixed(3)},asetpts=PTS-STARTPTS[a${i}];` : '')).join('')
        const cat = keep.map((_, i) => `[v${i}]` + (hasA ? `[a${i}]` : '')).join('') + `concat=n=${keep.length}:v=1:a=${hasA ? 1 : 0}[vc]` + (hasA ? '[ac]' : '')
        const scale = vert ? `;[vc]scale=${W}:1920:force_original_aspect_ratio=increase,crop=${W}:1920,setsar=1[vo]` : ';[vc]null[vo]'
        writeFileSync(join(work, 'f.txt'), parts + cat + scale)
        let r = await sh([FFMPEG, '-hide_banner', '-y', '-i', j.src, '-filter_complex_script', join(work, 'f.txt'), '-map', '[vo]', ...(hasA ? ['-map', '[ac]', '-c:a', 'aac', '-b:a', '160k'] : []), '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-pix_fmt', 'yuv420p', '-movflags', '+faststart', cut])
        if (r.code) throw new Error('ffmpeg: ' + r.err.trim().split('\n').pop())
        j.outDur = +(JSON.parse((await sh([FFPROBE, '-v', 'error', '-print_format', 'json', '-show_format', cut], 60000)).out || '{}').format?.duration || 0)
        let final = cut
        // 2) subtitles: transcribe the cut audio, then burn them in
        if (j.opts.subs && hasA) {
          set('subtitulando', 60)
          const key = jenv('OPENAI_API_KEY'); if (!key) throw new Error('Para subtítulos falta la clave de OpenAI en JARVIS')
          const mp3 = join(work, 'a.mp3'); r = await sh([FFMPEG, '-hide_banner', '-y', '-i', cut, '-vn', '-ac', '1', '-ar', '16000', '-b:a', '48k', mp3]); if (r.code) throw new Error('No pude sacar el audio')
          if (statSync(mp3).size > 24.5e6) throw new Error('El audio es demasiado largo para subtitular (máx. ~70 min)')
          const fd = new FormData(); fd.append('file', Bun.file(mp3), 'a.mp3'); fd.append('model', 'whisper-1'); fd.append('response_format', 'verbose_json'); fd.append('timestamp_granularities[]', 'word'); fd.append('timestamp_granularities[]', 'segment'); if (j.opts.lang) fd.append('language', j.opts.lang)
          const tr = await fetch('https://api.openai.com/v1/audio/transcriptions', { method: 'POST', headers: { authorization: 'Bearer ' + key }, body: fd, signal: AbortSignal.timeout(600000) })
          const tj: any = await tr.json(); if (!tr.ok) throw new Error('Transcripción: ' + (tj.error?.message || tr.status))
          // short caption chunks (≤ 4 words / 1.6 s) read better on a phone; fall back to segments
          const words: any[] = tj.words || [], cues: [number, number, string][] = []
          if (words.length) { let buf: any[] = []; for (const w of words) { buf.push(w); const span = buf[buf.length - 1].end - buf[0].start; if (buf.length >= (vert ? 3 : 5) || span > 1.6 || /[.,!?]$/.test(w.word)) { cues.push([buf[0].start, buf[buf.length - 1].end, buf.map(x => x.word).join(' ')]); buf = [] } } if (buf.length) cues.push([buf[0].start, buf[buf.length - 1].end, buf.map(x => x.word).join(' ')]) }
          else for (const s of tj.segments || []) cues.push([s.start, s.end, String(s.text).trim()])
          const srt = cues.map(([a, b, t], i) => `${i + 1}\n${srtTime(a)} --> ${srtTime(Math.max(b, a + 0.4))}\n${j.opts.upper ? t.toUpperCase() : t}\n`).join('\n')
          writeFileSync(join(work, 's.srt'), srt); j.srt = srt.slice(0, 20000)
          set('subtitulando', 80)
          const style = vert ? 'FontName=Arial,FontSize=15,Bold=1,PrimaryColour=&H00FFFFFF,OutlineColour=&H00000000,BorderStyle=1,Outline=2.4,Shadow=0,Alignment=2,MarginV=70' : 'FontName=Arial,FontSize=20,Bold=1,PrimaryColour=&H00FFFFFF,OutlineColour=&H00000000,BorderStyle=1,Outline=2,Shadow=0,Alignment=2,MarginV=36'
          const subbed = join(work, 'sub.mp4')
          const p2 = Bun.spawn([FFMPEG, '-hide_banner', '-y', '-i', 'cut.mp4', '-vf', `subtitles=s.srt:force_style='${style}'`, '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-pix_fmt', 'yuv420p', '-c:a', 'copy', '-movflags', '+faststart', 'sub.mp4'], { cwd: work, stdout: 'ignore', stderr: 'pipe', windowsHide: true })
          const e2 = new Response(p2.stderr).text(); if (await p2.exited) throw new Error('No pude grabar los subtítulos: ' + (await e2).trim().split('\n').pop())
          final = existsSync(subbed) ? subbed : cut
        }
        const base = basename(j.name, extname(j.name)).replace(/[\\/:*?"<>|]/g, '').slice(0, 80) || 'clip'
        let out = join(STUDIO, 'Listos', `${base} · ATRIO.mp4`); for (let i = 2; existsSync(out); i++) out = join(STUDIO, 'Listos', `${base} · ATRIO (${i}).mp4`)
        renameSync(final, out); j.out = out; set('listo', 100)
        event('ocio', `vídeo editado: ${basename(out)}`)
        try { for (const f of readdirSync(work)) unlinkSync(join(work, f)) } catch {}
      } catch (e: any) { j.status = 'error'; j.error = String(e?.message || e).slice(0, 200); saveJobs() }
    }
  } finally { running = false }
}

// ── HTTP ─────────────────────────────────────────────────────────────────────
export async function handle(req: Request, url: URL, body: any): Promise<Response | null> {
  const p = url.pathname
  if (!/^\/api\/(music|jf|padel|studio)\//.test(p)) return null
  const post = req.method === 'POST', qs = url.searchParams
  try {
    // ── música
    if (p === '/api/music/state' && !post) {
      const [pl, dv] = await Promise.all([spot('GET', '/me/player?additional_types=episode'), spot('GET', '/me/player/devices').catch(() => ({ devices: [] }))])
      return J({ playing: !!pl?.is_playing, track: track(pl?.item), progress: pl?.progress_ms || 0, shuffle: !!pl?.shuffle_state, repeat: pl?.repeat_state || 'off', device: pl?.device ? { id: pl.device.id, name: pl.device.name, type: pl.device.type, volume: pl.device.volume_percent } : null,
        context: pl?.context?.uri || null, devices: (dv?.devices || []).map((d: any) => ({ id: d.id, name: d.name, type: d.type, active: d.is_active, volume: d.volume_percent })) })
    }
    if (p === '/api/music/home' && !post) return J(await cached('home', 10 * 60e3, async () => {
      const [pls, recent, topT, topA, saved] = await Promise.all([spot('GET', '/me/playlists?limit=50'), spot('GET', '/me/player/recently-played?limit=30'), spot('GET', '/me/top/tracks?limit=20&time_range=short_term'), spot('GET', '/me/top/artists?limit=20&time_range=short_term'), spot('GET', '/me/tracks?limit=1')])
      const seen = new Set<string>(), rec = (recent?.items || []).map((i: any) => ({ ...track(i.track), at: +new Date(i.played_at), ctx: i.context?.uri })).filter((t: any) => !seen.has(t.id) && seen.add(t.id))
      const genres: Record<string, number> = {}; for (const a of topA?.items || []) for (const g of a.genres || []) genres[g] = (genres[g] || 0) + 1
      // minutes listened today / this week from recently played (Spotify keeps the last 50)
      return { playlists: (pls?.items || []).filter(Boolean).map((l: any) => ({ id: l.id, uri: l.uri, name: l.name, n: l.tracks?.total, art: img(l.images, 0), owner: l.owner?.display_name })), liked: { n: saved?.total || 0, uri: 'liked' },
        recent: rec.slice(0, 20), topTracks: (topT?.items || []).map(track), topArtists: (topA?.items || []).map((a: any) => ({ id: a.id, uri: a.uri, name: a.name, art: img(a.images, 1), genres: (a.genres || []).slice(0, 2) })),
        genres: Object.entries(genres).sort((a, b) => b[1] - a[1]).slice(0, 8).map(([g]) => g) }
    }))
    if (p === '/api/music/search' && !post) {
      const q = (qs.get('q') || '').trim(); if (!q) return J({ tracks: [], artists: [], playlists: [], albums: [] })
      const r = await spot('GET', `/search?${new URLSearchParams({ q, type: 'track,artist,playlist,album', limit: '10', market: 'ES' })}`)
      return J({ tracks: (r.tracks?.items || []).map(track), artists: (r.artists?.items || []).filter(Boolean).map((a: any) => ({ id: a.id, uri: a.uri, name: a.name, art: img(a.images, 1) })), playlists: (r.playlists?.items || []).filter(Boolean).map((l: any) => ({ id: l.id, uri: l.uri, name: l.name, art: img(l.images, 0), owner: l.owner?.display_name })), albums: (r.albums?.items || []).filter(Boolean).map((a: any) => ({ id: a.id, uri: a.uri, name: a.name, art: img(a.images, 1), artists: (a.artists || []).map((x: any) => x.name).join(', ') })) })
    }
    if (p === '/api/music/list' && !post) {
      // Spotify hands lists out in pages (50 liked songs / 100 playlist songs at a time): `next` is where the following page starts
      const raw = qs.get('id') || '', id = raw.replace(/[^A-Za-z0-9]/g, ''), off = Math.max(0, +(qs.get('offset') || 0) | 0)
      if (raw === 'liked') { const r = await spot('GET', `/me/tracks?limit=50&offset=${off}`); const n = r.total || 0
        return J({ name: 'Canciones que te gustan', uri: 'liked', n, tracks: (r.items || []).map((i: any) => track(i.track)).filter(Boolean), next: off + 50 < n ? off + 50 : null }) }
      const F = 'items(track(id,uri,name,duration_ms,explicit,artists(id,name),album(id,name,images),external_urls)),total'
      if (off > 0) { const r = await spot('GET', `/playlists/${id}/tracks?offset=${off}&limit=100&fields=${F}`); const n = r.total || 0
        return J({ n, tracks: (r.items || []).map((i: any) => track(i.track)).filter(Boolean), next: off + 100 < n ? off + 100 : null }) }
      const r = await spot('GET', `/playlists/${id}?fields=name,uri,images,description,owner(display_name),tracks(${F})`); const n = r.tracks?.total || 0
      return J({ name: r.name, uri: r.uri, art: img(r.images, 0), owner: r.owner?.display_name, desc: String(r.description || '').replace(/<[^>]+>/g, ''), n, tracks: (r.tracks?.items || []).map((i: any) => track(i.track)).filter(Boolean), next: n > 100 ? 100 : null })
    }
    if (p === '/api/music/album' && !post) {
      const id = (qs.get('id') || '').replace(/[^A-Za-z0-9]/g, ''); const a = await spot('GET', `/albums/${id}?market=ES`)
      const tr = (a.tracks?.items || []).map((t: any) => track({ ...t, album: { id: a.id, name: a.name, images: a.images } })).filter(Boolean)
      return J({ name: a.name, uri: a.uri, art: img(a.images, 0), owner: (a.artists || []).map((x: any) => x.name).join(', '), artistId: a.artists?.[0]?.id, year: String(a.release_date || '').slice(0, 4), type: a.album_type, n: a.total_tracks, tracks: tr, next: null })
    }
    if (p === '/api/music/artist' && !post) {
      const id = (qs.get('id') || '').replace(/[^A-Za-z0-9]/g, '')
      const [a, top, albs] = await Promise.all([spot('GET', `/artists/${id}`), spot('GET', `/artists/${id}/top-tracks?market=ES`).catch(() => ({ tracks: [] })), spot('GET', `/artists/${id}/albums?include_groups=album,single&limit=20&market=ES`).catch(() => ({ items: [] }))])
      const seen = new Set<string>()
      return J({ name: a.name, uri: a.uri, art: img(a.images, 0), followers: a.followers?.total || 0, genres: (a.genres || []).slice(0, 3), top: (top.tracks || []).map(track).filter(Boolean).slice(0, 10),
        albums: (albs.items || []).filter((x: any) => x && !seen.has(x.name.toLowerCase()) && seen.add(x.name.toLowerCase())).map((x: any) => ({ id: x.id, uri: x.uri, name: x.name, art: img(x.images, 1), year: String(x.release_date || '').slice(0, 4), type: x.album_type })) })
    }
    if (p === '/api/music/queue' && !post) {
      const q = await spot('GET', '/me/player/queue').catch(() => null)
      return J({ now: track(q?.currently_playing), next: (q?.queue || []).map(track).filter(Boolean).slice(0, 20) })
    }
    if (p === '/api/music/lyrics' && !post) {
      // Spotify does not share lyrics; LRCLIB is a free open lyrics library (only the song title and artist are sent)
      const t = (qs.get('track') || '').slice(0, 200), ar = (qs.get('artist') || '').split(',')[0].trim().slice(0, 120), al = (qs.get('album') || '').slice(0, 200), d = Math.round(+(qs.get('dur') || 0))
      if (!t || !ar) return J({ found: false })
      const key = `ly:${ar}|${t}`.toLowerCase(); if (lyr.has(key)) return J(lyr.get(key))
      const H = { 'user-agent': 'ATRIO-hub/1.0 (personal music player)' }
      let r: any = null
      try { const u = new URLSearchParams({ track_name: t, artist_name: ar, ...(al ? { album_name: al } : {}), ...(d ? { duration: String(d) } : {}) }); const x = await fetch('https://lrclib.net/api/get?' + u, { headers: H, signal: AbortSignal.timeout(10000) }); if (x.ok) r = await x.json() } catch {}
      if (!r || (!r.syncedLyrics && !r.plainLyrics)) { try { const x = await fetch('https://lrclib.net/api/search?' + new URLSearchParams({ track_name: t.replace(/\s*[\(\[-].*$/, ''), artist_name: ar }), { headers: H, signal: AbortSignal.timeout(10000) }); if (x.ok) { const L: any[] = await x.json(); r = L.find(z => z.syncedLyrics && (!d || Math.abs((z.duration || 0) - d) < 6)) || L.find(z => z.syncedLyrics) || L.find(z => z.plainLyrics) || null } } catch {} }
      const lines = r?.syncedLyrics ? String(r.syncedLyrics).split('\n').map((l: string) => { const m = l.match(/^\[(\d+):(\d+(?:\.\d+)?)\]\s?(.*)$/); return m ? { t: Math.round((+m[1] * 60 + +m[2]) * 1000), l: m[3] } : null }).filter(Boolean) : null
      const out = r ? { found: true, synced: !!lines?.length, lines: lines || String(r.plainLyrics || '').split('\n').map((l: string) => ({ t: -1, l })), instrumental: !!r.instrumental } : { found: false }
      if (lyr.size > 300) lyr.clear(); lyr.set(key, out); return J(out)
    }
    if (p === '/api/music/play' && post) {
      const devId = body.device || await pickDevice(body.wait ? 24000 : 0)
      if (!devId) return J({ needApp: true })
      const dev = `?device_id=${encodeURIComponent(devId)}`
      // "Aleatorio" starts on a random song and turns Spotify's shuffle on; "Reproducir" plays in order
      const setShuffle = () => typeof body.shuffle === 'boolean' ? spot('PUT', `/me/player/shuffle?state=${body.shuffle}&device_id=${encodeURIComponent(devId)}`).catch(() => null) : null
      let b: any = {}
      if (body.uri === 'liked') {
        // Liked songs as a real context (keeps going through all of them); if Spotify refuses it, the 100 songs from the tapped one
        const off = Math.max(0, +body.offset || 0)
        try { const me = meId || (meId = (await spot('GET', '/me'))?.id); if (me) { await spot('PUT', `/me/player/play${dev}`, { context_uri: `spotify:user:${me}:collection`, offset: { position: off } }); await setShuffle(); return J({ ok: true }) } } catch {}
        const [a, c] = await Promise.all([spot('GET', `/me/tracks?limit=50&offset=${off}`), spot('GET', `/me/tracks?limit=50&offset=${off + 50}`).catch(() => ({ items: [] }))])
        b = { uris: [...(a.items || []), ...(c.items || [])].map((i: any) => i.track?.uri).filter(Boolean) }
      }
      else if (Array.isArray(body.uris) && body.uris.length) b = { uris: body.uris.filter((u: any) => /^spotify:(track|episode):[A-Za-z0-9]+$/.test(String(u))).slice(0, 100), offset: { position: Math.max(0, +body.offset || 0) } }
      else if (/^spotify:track:/.test(body.uri || '')) b = body.context ? { context_uri: body.context, offset: { uri: body.uri } } : { uris: [body.uri] }
      else if (/^spotify:/.test(body.uri || '')) b = { context_uri: body.uri, ...(body.offset != null ? { offset: { position: +body.offset } } : {}) }
      await spot('PUT', `/me/player/play${dev}`, b); await setShuffle(); return J({ ok: true })
    }
    if (p === '/api/music/control' && post) {
      const a = String(body.a || ''), v = body.v
      if (a === 'pause') await spot('PUT', '/me/player/pause'); else if (a === 'play') { const cur = await spot('GET', '/me/player').catch(() => null); if (cur?.device?.is_active) await spot('PUT', '/me/player/play'); else { const id = await pickDevice(0); if (!id) return J({ needApp: true }); await spot('PUT', '/me/player', { device_ids: [id], play: true }) } }
      else if (a === 'next') await spot('POST', '/me/player/next'); else if (a === 'prev') await spot('POST', '/me/player/previous')
      else if (a === 'seek') await spot('PUT', `/me/player/seek?position_ms=${Math.max(0, Math.round(+v || 0))}`)
      else if (a === 'volume') await spot('PUT', `/me/player/volume?volume_percent=${Math.min(100, Math.max(0, Math.round(+v || 0)))}`)
      else if (a === 'shuffle') await spot('PUT', `/me/player/shuffle?state=${v ? 'true' : 'false'}`)
      else if (a === 'repeat') await spot('PUT', `/me/player/repeat?state=${['off', 'context', 'track'].includes(v) ? v : 'off'}`)
      else if (a === 'device') await spot('PUT', '/me/player', { device_ids: [String(v)], play: true })
      else if (a === 'queue') await spot('POST', `/me/player/queue?uri=${encodeURIComponent(String(v))}`)
      else return E('Acción no válida')
      return J({ ok: true })
    }
    // ── películas (Jellyfin)
    if (p === '/api/jf/status' && !post) {
      const s = await jfStatus(); let libs: any[] = []
      if (s.state === 'ready') { try { libs = (await jf(`/Users/${jfc().user}/Views`)).Items.map((x: any) => ({ id: x.Id, name: x.Name, type: x.CollectionType })) } catch (e: any) { return J({ ...s, state: 'badkey', error: e.message }) } }
      return J({ ...s, libs, folders: [join(homedir(), 'Videos', 'Películas'), join(homedir(), 'Videos', 'Series')], user: jfc().userName })
    }
    if (p === '/api/jf/setup' && post) {
      const k = String(body.k || '').trim(); if (!/^[a-f0-9]{32}$/i.test(k)) return E('La clave API de Jellyfin son 32 letras y números')
      const old = jfc(); wj('jellyfin.json', { k })
      try {
        const users = await jf('/Users'); const u = users.find((x: any) => x.Policy?.IsAdministrator) || users[0]; if (!u) throw new Error('Jellyfin no tiene usuarios')
        wj('jellyfin.json', { k, user: u.Id, userName: u.Name }); event('ocio', 'Jellyfin conectado'); return J({ ok: true, user: u.Name })
      } catch (e: any) { wj('jellyfin.json', old); return E(e.message) }
    }
    const U = () => { const u = jfc().user; if (!u) throw new Error('Conecta Jellyfin primero'); return u }
    if (p === '/api/jf/home' && !post) {
      const u = U(), q = `Fields=${FIELDS}&EnableImageTypes=Primary,Backdrop,Thumb&ImageTypeLimit=1`
      const [resume, next, movies, shows, favs] = await Promise.all([
        jf(`/Users/${u}/Items/Resume?Limit=12&MediaTypes=Video&${q}`), jf(`/Shows/NextUp?UserId=${u}&Limit=12&${q}`),
        jf(`/Users/${u}/Items/Latest?IncludeItemTypes=Movie&Limit=16&${q}`), jf(`/Users/${u}/Items/Latest?IncludeItemTypes=Series&Limit=16&${q}`),
        jf(`/Users/${u}/Items?Filters=IsFavorite&Recursive=true&IncludeItemTypes=Movie,Series&Limit=20&${q}`)])
      return J({ resume: resume.Items.map(item), next: next.Items.map(item), movies: movies.map(item), shows: shows.map(item), favs: favs.Items.map(item) })
    }
    if (p === '/api/jf/items' && !post) {
      const u = U(), type = qs.get('type') === 'Series' ? 'Series' : 'Movie', start = +(qs.get('start') || 0)
      const sort = { name: 'SortName', added: 'DateCreated', year: 'ProductionYear', rating: 'CommunityRating' }[qs.get('sort') || 'added'] || 'DateCreated'
      const p2 = new URLSearchParams({ IncludeItemTypes: type, Recursive: 'true', Fields: FIELDS, SortBy: sort + ',SortName', SortOrder: sort === 'SortName' ? 'Ascending' : 'Descending', StartIndex: String(start), Limit: '60', EnableImageTypes: 'Primary,Backdrop' })
      if (qs.get('q')) p2.set('SearchTerm', qs.get('q')!); if (qs.get('genre')) p2.set('Genres', qs.get('genre')!); if (qs.get('unplayed')) p2.set('Filters', 'IsUnplayed')
      const r = await jf(`/Users/${u}/Items?${p2}`); return J({ items: r.Items.map(item), total: r.TotalRecordCount })
    }
    if (p === '/api/jf/item' && !post) {
      const u = U(), id = (qs.get('id') || '').replace(/[^a-f0-9]/gi, ''), x = await jf(`/Users/${u}/Items/${id}?Fields=${FIELDS},People,Studios,Taglines`)
      const out: any = { ...item(x), people: (x.People || []).filter((p: any) => p.Type === 'Actor' || p.Type === 'Director').slice(0, 12).map((p: any) => ({ name: p.Name, role: p.Role || p.Type })), tagline: x.Taglines?.[0],
        audio: (x.MediaStreams || []).filter((s: any) => s.Type === 'Audio').map((s: any) => s.DisplayTitle).slice(0, 6), subs: (x.MediaStreams || []).filter((s: any) => s.Type === 'Subtitle').map((s: any) => s.DisplayTitle).slice(0, 10) }
      // audio/subtitle tracks with their stream index, for the Audio · Subtítulos chooser
      if (x.MediaStreams) out.tracks = trackList(x.MediaStreams)
      if (x.Type === 'Series') { const s = await jf(`/Shows/${id}/Seasons?UserId=${u}&Fields=UserData`); out.seasons = s.Items.map((z: any) => ({ id: z.Id, name: z.Name, n: z.IndexNumber, unplayed: z.UserData?.UnplayedItemCount })) }
      return J(out)
    }
    if (p === '/api/jf/tracks' && !post) {   // languages available across a film or a whole series (Audio · Subtítulos chooser)
      const u = U(), id = (qs.get('id') || '').replace(/[^a-f0-9]/gi, '')
      const x = await jf(`/Users/${u}/Items/${id}?Fields=MediaStreams`)
      const items = x.Type === 'Series' ? (await jf(`/Users/${u}/Items?ParentId=${id}&Recursive=true&IncludeItemTypes=Episode&Fields=MediaStreams&Limit=400`)).Items : [x]
      const audio = new Map<string, { key: string; n: number }>(), subs = new Map<string, { key: string; n: number }>()
      for (const it of items) { const t = trackList(it.MediaStreams || [])
        for (const k of new Set(t.audio.map((a) => a.key))) audio.set(k, { key: k, n: (audio.get(k)?.n || 0) + 1 })
        for (const k of new Set(t.subs.map((a) => a.key))) subs.set(k, { key: k, n: (subs.get(k)?.n || 0) + 1 }) }
      return J({ total: items.length, audio: [...audio.values()], subs: [...subs.values()] })
    }
    if (p === '/api/jf/episodes' && !post) {
      const u = U(), sid = (qs.get('series') || '').replace(/[^a-f0-9]/gi, ''), season = (qs.get('season') || '').replace(/[^a-f0-9]/gi, '')
      const r = await jf(`/Shows/${sid}/Episodes?UserId=${u}&SeasonId=${season}&Fields=${FIELDS}`); return J({ items: r.Items.map(item) })
    }
    if (p.startsWith('/api/jf/img/') && !post) {
      const id = p.slice(12).replace(/[^a-f0-9]/gi, ''), type = ['Primary', 'Backdrop', 'Thumb'].includes(qs.get('type') || '') ? qs.get('type') : 'Primary', w = Math.min(1600, Math.max(80, +(qs.get('w') || 360)))
      const r = await fetch(`${JF}/Items/${id}/Images/${type}?fillWidth=${w}&quality=82`, { headers: { authorization: jfAuth() }, signal: AbortSignal.timeout(20000) })
      if (!r.ok) return new Response('', { status: 404 })
      return new Response(r.body, { headers: { 'content-type': r.headers.get('content-type') || 'image/jpeg', 'cache-control': 'private, max-age=86400' } })
    }
    if (p.startsWith('/api/jf/v/') && !post) {   // HLS: /api/jf/v/<itemId>/<master.m3u8 | main.m3u8 | hls1/…>
      const m = p.match(/^\/api\/jf\/v\/([a-f0-9]{32})\/([A-Za-z0-9/._-]{1,200})$/i); if (!m) return E('no', 404)
      const vt = qs.get('vt') || ''; const q = new URLSearchParams(qs); q.delete('vt'); q.delete('token'); q.delete('ql'); q.delete('at')
      let subStream: any = null   // the subtitle track sent as HLS, to label it for the iPhone below
      if (m[2] === 'master.m3u8') {
        // subtitles: when the audio isn't Spanish or English (anime…), send the English track (Spanish if there's
        // no English) as a default+forced HLS subtitle, which the iPhone player shows on its own; CC menu can change it
        // (SubtitleStreamIndex=-1 = the user turned subtitles off; AudioStreamIndex = the audio the user chose)
        if (!q.has('SubtitleStreamIndex')) try {
          const it: any = await jf(`/Users/${U()}/Items/${m[1]}?Fields=MediaStreams`)
          const st: any[] = it?.MediaStreams || [], ai = q.get('AudioStreamIndex')
          const au = (ai != null && st.find((s) => s.Type === 'Audio' && String(s.Index) === ai)) || st.find((s) => s.Type === 'Audio' && s.IsDefault) || st.find((s) => s.Type === 'Audio')
          const lang = String(au?.Language || '').toLowerCase()
          if (au && lang && !/^(spa|es|eng|en)$/.test(lang)) {
            const subs = st.filter((s) => s.Type === 'Subtitle' && !/sign|song|karaoke|commentary/i.test(s.Title || ''))
            const pick = (re: RegExp) => subs.find((s) => re.test(s.Language || '') && !/latin/i.test(s.Title || '')) || subs.find((s) => re.test(s.Language || ''))
            const sub = pick(/^(eng|en)$/i) || pick(/^(spa|es)$/i)
            if (sub) { q.set('SubtitleStreamIndex', String(sub.Index)); q.set('SubtitleMethod', 'Hls') }
          }
        } catch {}
        else if (Number(q.get('SubtitleStreamIndex')) >= 0 && !q.has('SubtitleMethod')) q.set('SubtitleMethod', 'Hls')
        // image subtitles (Blu-ray PGS, DVD) can't be sent as text: Jellyfin draws them into the video, re-encoding
        // it live (on the NVIDIA GPU: Jellyfin is set to NVENC), at full 1080p
        if (q.get('SubtitleMethod') === 'Hls' && Number(q.get('SubtitleStreamIndex')) >= 0) try {
          const it: any = await jf(`/Users/${U()}/Items/${m[1]}?Fields=MediaStreams`)
          const s = (it?.MediaStreams || []).find((z: any) => z.Type === 'Subtitle' && String(z.Index) === q.get('SubtitleStreamIndex'))
          subStream = s || null
          if (s &&(s.IsTextSubtitleStream === false || /pgs|dvd|dvb|vobsub/i.test(s.Codec || ''))) { q.set('SubtitleMethod', 'Encode'); q.set('VideoCodec', 'h264'); q.set('MaxStreamingBitrate', '10000000'); q.set('MaxHeight', '1080'); q.set('MaxWidth', '1920'); q.set('VideoBitrate', '8000000'); q.set('AudioBitrate', '192000') }   // explicit, or Jellyfin falls back to ~234p
        } catch {}
        for (const [k, v] of Object.entries({ MediaSourceId: m[1], DeviceId: 'origen-phone', VideoCodec: 'h264,hevc', AudioCodec: 'aac,mp3,ac3,eac3', MaxStreamingBitrate: '12000000', TranscodingMaxAudioChannels: '2', SegmentContainer: 'mp4', MinSegments: '1', BreakOnNonKeyFrames: 'true', h264Profile: 'high,main,baseline', RequireAvc: 'false', PlaySessionId: q.get('PlaySessionId') || randomBytes(8).toString('hex') })) if (!q.has(k)) q.set(k, v)
      }
      q.set('api_key', jfc().k || '')
      const at = Math.min(864e2, Math.max(0, Number(qs.get('at')) || 0))
      const isMaster = m[2] === 'master.m3u8'
      if (m[2].startsWith('hls1/')) pieceAsked(q.get('PlaySessionId') || '', q.get('DeviceId') || '')
      let many: string | null = null
      if (isMaster && qs.get('ql') !== 'orig') try {
        const rungs = rungsFor(await jf(`/Users/${U()}/Items/${m[1]}?Fields=MediaStreams,MediaSources`))
        if (rungs.length) { newFilm(q.get('PlaySessionId')!); many = await ladder(m[1], q, rungs, at) }
      } catch {}   // anything odd: the original, as before
      const r = many ? new Response(many, { headers: { 'content-type': 'application/vnd.apple.mpegurl' } }) : await fetch(`${JF}/videos/${m[1]}/${m[2]}?${q}`, { headers: { authorization: jfAuth() }, signal: AbortSignal.timeout(120000) })
      const ct = r.headers.get('content-type') || ''
      // The iPhone hides subtitle tracks marked FORCED (some files flag their only English track that way) and,
      // with no LANGUAGE, doesn't know what the track is (it then only offers its own "translated" captions).
      // So the subtitle track is always labelled with its language and never forced; DEFAULT keeps it on.
      const fixSubs = (t: string) => !subStream ? t : t.replace(/^#EXT-X-MEDIA:TYPE=SUBTITLES,.*$/gm, (line) => {
        const l = String(subStream.Language || '').toLowerCase(), iso = ({ eng: 'en', spa: 'es', jpn: 'ja', por: 'pt', fre: 'fr', fra: 'fr', ger: 'de', deu: 'de', ita: 'it' } as any)[l] || l.slice(0, 2) || 'und'
        const name = ({ en: 'English', es: /latin/i.test(subStream.Title || '') ? 'Español (Latinoamérica)' : 'Español', ja: '日本語', pt: 'Português', fr: 'Français', de: 'Deutsch', it: 'Italiano' } as any)[iso] || subStream.DisplayTitle || 'Subtítulos'
        return line.replace(/NAME="[^"]*"/, `NAME="${name}"`).replace(/,LANGUAGE="[^"]*"/, '').replace(/FORCED=YES/, 'FORCED=NO').replace(/AUTOSELECT=NO/, 'AUTOSELECT=YES').replace(/^#EXT-X-MEDIA:TYPE=SUBTITLES,/, `#EXT-X-MEDIA:TYPE=SUBTITLES,LANGUAGE="${iso}",`)
      })
      if (/mpegurl/i.test(ct) || m[2].endsWith('.m3u8')) return new Response(rewritePlaylist(fixSubs(isMaster && !many && at > 1 ? (await r.text()).replace(/^#EXTM3U\r?\n/, z => z + startTag(at)[0] + '\n') : await r.text()), vt), { status: r.status, headers: { 'content-type': 'application/vnd.apple.mpegurl', 'cache-control': 'no-store' } })
      // subtitle pieces converted from ASS keep styling codes like {bg} or {\i1}: strip them
      // and Jellyfin's timing header says the video starts at 10 s (MPEGTS:900000, right for .ts segments) while
      // our fMP4 video starts at 0, so every line showed up ~10 s late: pin it to 0
      if (m[2].endsWith('.vtt')) return new Response((await r.text()).replace(/\{[^}]*\}/g, '').replace(/X-TIMESTAMP-MAP=MPEGTS:\d+/, 'X-TIMESTAMP-MAP=MPEGTS:0'), { status: r.status, headers: { 'content-type': 'text/vtt; charset=utf-8', 'cache-control': 'no-store' } })
      const h: Record<string, string> = { 'content-type': ct || 'video/mp4', 'cache-control': 'no-store' }; const cl = r.headers.get('content-length'); if (cl) h['content-length'] = cl
      return new Response(r.body, { status: r.status, headers: h })
    }
    if (p === '/api/jf/progress' && post) {   // where the user stopped (Jellyfin keeps "seguir viendo")
      const u = U(), id = String(body.id || '').replace(/[^a-f0-9]/gi, ''), pos = Math.max(0, +body.pos || 0), dur = +body.dur || 0
      // end the stream on Jellyfin's side (frees the conversion); it does NOT store the position for an API key
      jf('/Sessions/Playing/Stopped', { method: 'POST', body: JSON.stringify({ ItemId: id, PositionTicks: Math.round(pos * 1e7), PlaySessionId: String(body.ps || '') }) }).catch(() => {})
      for (const [k, c] of conv) if (k.slice(0, -1) === String(body.ps || '')) stopConv(k, c.dev)   // closed: stop converting
      if (dur && pos / dur > 0.92) { await jf(`/Users/${u}/PlayedItems/${id}`, { method: 'POST' }); return J({ ok: true, done: true }) }
      // the position is written straight into the user's watch data (newer route first, older Jellyfin as fallback)
      const ud = JSON.stringify({ PlaybackPositionTicks: Math.round(pos * 1e7), LastPlayedDate: new Date().toISOString() })
      await jf(`/UserItems/${id}/UserData?userId=${u}`, { method: 'POST', body: ud }).catch(() => jf(`/Users/${u}/Items/${id}/UserData`, { method: 'POST', body: ud }))
      return J({ ok: true, pos })
    }
    if (p === '/api/jf/mark' && post) {
      const u = U(), id = String(body.id || '').replace(/[^a-f0-9]/gi, '')
      if (body.what === 'fav') await jf(`/Users/${u}/FavoriteItems/${id}`, { method: body.on ? 'POST' : 'DELETE' })
      else await jf(`/Users/${u}/PlayedItems/${id}`, { method: body.on ? 'POST' : 'DELETE' })
      return J({ ok: true })
    }
    if (p === '/api/jf/scanstate' && !post) {   // read-only: is Jellyfin's library scan running, and how far
      const tasks: any[] = await jf('/ScheduledTasks?isHidden=false').catch(() => [])
      const t = (Array.isArray(tasks) ? tasks : []).find((x: any) => x.Key === 'RefreshLibrary' || /scan media library|escanear/i.test(x.Name || ''))
      const c: any = await jf('/Items/Counts').catch(() => null)
      return J({ running: t?.State === 'Running', progress: typeof t?.CurrentProgressPercentage === 'number' ? Math.round(t.CurrentProgressPercentage) : null, counts: c ? { movies: c.MovieCount || 0, series: c.SeriesCount || 0, episodes: c.EpisodeCount || 0 } : null })
    }
    if (p === '/api/jf/scan' && post) { await jf('/Library/Refresh', { method: 'POST' }); event('ocio', 'Jellyfin: buscando películas nuevas'); return J({ ok: true }) }
    // ── pádel
    if (p === '/api/padel/clubs' && !post) {
      const at = { lat: +(qs.get('lat') || HOME.lat), lon: +(qs.get('lon') || HOME.lon) }
      let list: any[] = [], err = '', loading = false
      try { const run = clubs(at, qs.get('force') === '1'); run.catch(() => {}); const r = await Promise.race([run, new Promise<null>(res => setTimeout(() => res(null), 24000))]); if (r) list = r; else loading = true } catch (e: any) { err = e.message }
      return J({ clubs: clubsView(rj('padel.json', {}), list, at), error: err, loading })
    }
    if (p === '/api/padel/weather' && !post) return J({ hours: await weather({ lat: +(qs.get('lat') || HOME.lat), lon: +(qs.get('lon') || HOME.lon) }) })
    if (p === '/api/padel/data' && !post) { const d = rj('padel.json', {}); return J({ matches: d.matches || [], fav: d.fav || [], clubs: d.clubs || [] }) }
    if (p === '/api/padel/save' && post) {
      wj('padel.json', padelSave(rj('padel.json', { matches: [], fav: [], clubs: [] }), body, randomBytes(4).toString('hex'))); return J({ ok: true })
    }
    // ── estudio
    if (p === '/api/studio/jobs' && !post) {
      if (!jobs.length) jobs = rj('studio.json', []).map((j: Job) => (['analizando', 'cortando', 'subtitulando'].includes(j.status) ? { ...j, status: 'cola' } : j))
      if (jobs.some(j => j.status === 'cola')) runJobs()
      const ready = existsSync(join(STUDIO, 'Listos')) ? readdirSync(join(STUDIO, 'Listos')).filter(f => /\.(mp4|mov)$/i.test(f)).map(f => { const s = statSync(join(STUDIO, 'Listos', f)); return { name: f, size: s.size, at: +s.mtime } }).sort((a, b) => b.at - a.at).slice(0, 40) : []
      return J({ jobs: jobs.map(({ src, out, srt, ...j }) => ({ ...j, file: out ? basename(out) : null, hasSrt: !!srt })), ready, folder: STUDIO, subsReady: !!jenv('OPENAI_API_KEY') })
    }
    if (p === '/api/studio/add' && post) {
      if (!jobs.length) jobs = rj('studio.json', [])
      const tmp = takeUpload(String(body.up || '')), name = String(body.name || 'clip.mp4').replace(/[\\/:*?"<>|]/g, '').slice(0, 100) || 'clip.mp4'
      let src = join(STUDIO, 'Originales', name); for (let i = 2; existsSync(src); i++) src = join(STUDIO, 'Originales', basename(name, extname(name)) + ` (${i})` + (extname(name) || '.mp4'))
      renameSync(tmp, src)
      const j: Job = { id: randomBytes(6).toString('hex'), name, src, status: 'cola', pct: 0, at: Date.now(), opts: { cut: body.cut !== false, subs: !!body.subs, format: body.format === 'vertical' ? 'vertical' : 'original', upper: !!body.upper, lang: /^[a-z]{2}$/.test(body.lang || '') ? body.lang : 'es', noise: Math.max(-60, Math.min(-20, +body.noise || -35)), gap: Math.max(0.3, Math.min(2, +body.gap || 0.6)) } }
      jobs.unshift(j); saveJobs(); runJobs(); event('ocio', `vídeo recibido para editar: ${name}`); return J({ ok: true, id: j.id })
    }
    if (p === '/api/studio/file' && !post) {
      const n = basename(qs.get('n') || ''), f = join(STUDIO, 'Listos', n); if (!n || !existsSync(f)) return E('No existe', 404)
      return new Response(Bun.file(f), { headers: { 'content-type': 'video/mp4', 'content-length': String(statSync(f).size), 'content-disposition': `attachment; filename*=UTF-8''${encodeURIComponent(n)}` } })
    }
    if (p === '/api/studio/remove' && post) { jobs = jobs.filter(j => j.id !== body.id || ['analizando', 'cortando', 'subtitulando'].includes(j.status)); saveJobs(); return J({ ok: true }) }
    return E('no existe', 404)
  } catch (e: any) { return E(e?.message || String(e), 502) }
}
