// Atrio · Ocio › Latas: from a product photo to just the can, on nothing (transparent), upright and trimmed.
//  - studio(): photos on a plain background. The background is removed from the edges inwards.
//  - quad():   any other photo, from the can's four corners: straightened and cut with a can's outline.
// Pictures are decoded and encoded by ffmpeg (already used by the hub); the pixels are handled here.
export type Px = { w: number; h: number; d: Uint8Array }

async function ff(bin: string, args: string[], input: Uint8Array, ms = 20000): Promise<Uint8Array> {
  const p = Bun.spawn([bin, '-hide_banner', '-loglevel', 'error', ...args], { stdin: new Blob([input]), stdout: 'pipe', stderr: 'pipe', windowsHide: true })
  const t = setTimeout(() => { try { p.kill() } catch {} }, ms)
  const [o, e] = await Promise.all([new Response(p.stdout).arrayBuffer(), new Response(p.stderr).text(), p.exited]); clearTimeout(t)
  if (!o.byteLength) throw new Error('imagen ilegible: ' + e.slice(0, 80)); return new Uint8Array(o)
}
/** Any picture → RGBA, at most `max` on its longer side. The PAM header carries the size. */
export async function decode(bin: string, img: Uint8Array, max = 1600): Promise<Px> {
  const o = await ff(bin, ['-i', 'pipe:0', '-frames:v', '1', '-vf', `scale='min(${max},iw)':'min(${max},ih)':force_original_aspect_ratio=decrease:flags=lanczos,format=rgba`, '-f', 'image2pipe', '-c:v', 'pam', 'pipe:1'], img)
  const head = new TextDecoder().decode(o.subarray(0, 200)), end = head.indexOf('ENDHDR\n') + 7
  const w = +(head.match(/WIDTH (\d+)/)?.[1] || 0), h = +(head.match(/HEIGHT (\d+)/)?.[1] || 0)
  if (end < 8 || !w || !h || o.length < end + w * h * 4) throw new Error('imagen ilegible'); return { w, h, d: o.slice(end, end + w * h * 4) }
}
/** For the page: a tenth of the weight of a PNG, still transparent. */
export const webp = (bin: string, p: Px, h: number) => ff(bin, ['-f', 'rawvideo', '-pix_fmt', 'rgba', '-s', `${p.w}x${p.h}`, '-i', 'pipe:0', '-vf', `premultiply=inplace=1,scale=-2:${h}:flags=lanczos,unpremultiply=inplace=1`, '-frames:v', '1', '-c:v', 'libwebp', '-pix_fmt', 'yuva420p', '-quality', '90', '-f', 'webp', 'pipe:1'], p.d)
export const png = (bin: string, p: Px, h: number) => ff(bin, ['-f', 'rawvideo', '-pix_fmt', 'rgba', '-s', `${p.w}x${p.h}`, '-i', 'pipe:0', '-vf', `premultiply=inplace=1,scale=-2:${h}:flags=lanczos,unpremultiply=inplace=1`, '-frames:v', '1', '-f', 'image2pipe', '-c:v', 'png', 'pipe:1'], p.d)

const med = (a: number[]) => a.sort((x, y) => x - y)[a.length >> 1]
/** null when the background isn't plain or what is left isn't shaped like a can. */
export function studio(p: Px): Px | null {
  const { w, h, d } = p, at = (x: number, y: number) => (y * w + x) * 4
  const k = Math.max(2, Math.round(Math.min(w, h) * .012)), cs: number[][] = []
  for (const [x0, y0] of [[0, 0], [w - k, 0], [0, h - k], [w - k, h - k]]) { const c = [[], [], [], []] as number[][]; for (let y = 0; y < k; y++) for (let x = 0; x < k; x++) for (let i = 0; i < 4; i++) c[i].push(d[at(x0 + x, y0 + y) + i]); cs.push(c.map(med)) }
  const clear = cs.every(c => c[3] < 20), bg = [0, 1, 2].map(i => med(cs.map(c => c[i])))
  if (!clear && cs.some(c => Math.max(...[0, 1, 2].map(i => Math.abs(c[i] - bg[i]))) > 14)) return null
  const lum = (bg[0] + bg[1] + bg[2]) / 3; if (!clear && lum > 28 && lum < 215) return null   // only near-white or near-black studio backgrounds
  const tol = lum > 215 ? 11 : 13, isBg = (i: number) => clear ? d[i + 3] < 40 : Math.max(Math.abs(d[i] - bg[0]), Math.abs(d[i + 1] - bg[1]), Math.abs(d[i + 2] - bg[2])) <= tol
  const out = new Uint8Array(w * h), q: number[] = []; const push = (x: number, y: number) => { const n = y * w + x; if (!out[n] && isBg(n * 4)) { out[n] = 1; q.push(n) } }
  for (let x = 0; x < w; x++) { push(x, 0); push(x, h - 1) } for (let y = 0; y < h; y++) { push(0, y); push(w - 1, y) }
  while (q.length) { const n = q.pop()!, x = n % w, y = (n / w) | 0; if (x) push(x - 1, y); if (x < w - 1) push(x + 1, y); if (y) push(x, y - 1); if (y < h - 1) push(x, y + 1) }
  // separate pieces: the biggest is the can; anything beside it (a shop's icon, a badge) goes, what is above or below stays (lid, base)
  const seen = new Uint8Array(w * h), parts: { px: number[]; a: number; b: number }[] = []
  for (let n0 = 0; n0 < w * h; n0++) { if (out[n0] || seen[n0]) continue; const px = [n0]; seen[n0] = 1; let a = w, b = 0; for (let i = 0; i < px.length; i++) { const n = px[i], x = n % w; if (x < a) a = x; if (x > b) b = x; for (const m of [x ? n - 1 : -1, x < w - 1 ? n + 1 : -1, n - w, n + w]) if (m >= 0 && m < w * h && !out[m] && !seen[m]) { seen[m] = 1; px.push(m) } } parts.push({ px, a, b }) }
  if (!parts.length) return null; const main = parts.reduce((m, c) => c.px.length > m.px.length ? c : m), slack = (main.b - main.a) * .04
  for (const c of parts) if (c !== main && (c.a < main.a - slack || c.b > main.b + slack)) for (const n of c.px) out[n] = 1
  // each row from its first to its last pixel of can: what is inside always belongs to the can
  const L = new Array(h).fill(-1), R = new Array(h).fill(-1), need = Math.max(3, w * .01)
  const win = Math.max(6, Math.round(w * .04)), solid = (x: number, y: number, s: number) => { let n = 0; for (let i = 0; i < win; i++) { const q = x + i * s; if (q >= 0 && q < w && !out[y * w + q]) n++ } return n >= win * .7 }   // a speck of dirt or a halo is no edge: there must be can behind it
  for (let y = 0; y < h; y++) { let run = 0; for (let x = 0; x < w; x++) { run = out[y * w + x] ? 0 : run + 1; if (run >= need && solid(x - Math.ceil(need) + 1, y, 1)) { L[y] = Math.max(0, x - Math.ceil(need) + 1); break } } run = 0; for (let x = w - 1; x >= 0; x--) { run = out[y * w + x] ? 0 : run + 1; if (run >= need && solid(x + Math.ceil(need) - 1, y, -1)) { R[y] = Math.min(w - 1, x + Math.ceil(need) - 1); break } } }
  let top = L.findIndex(v => v >= 0), bot = h - 1; while (bot > 0 && L[bot] < 0) bot--
  return top < 0 ? null : shape(p, L, R, top, bot)
}
function shape(p: Px, L: number[], R: number[], top: number, bot: number): Px | null {
  const { w, d } = p, H = bot - top + 1, body: number[] = [], lo: number[] = [], hi: number[] = []
  for (let y = top + (H * .25 | 0); y < top + H * .75; y++) if (L[y] >= 0) { body.push(R[y] - L[y] + 1); lo.push(L[y]); hi.push(R[y]) }
  if (body.length < H * .45) return null
  const l0 = lo.sort((a, b) => a - b)[lo.length * .1 | 0], r0 = hi.sort((a, b) => a - b)[hi.length * .9 | 0], W = r0 - l0 + 1
  if (H / W < 1.7 || H / W > 3.4) return null                                       // a can standing up: 250 ml ≈ 2.5, 500 ml ≈ 2.55, 330 ml ≈ 1.9
  // sides must be straight: silver panels melt into white, so a third of each side is enough, and most rows need one good side
  const okL = (y: number) => L[y] >= 0 && Math.abs(L[y] - l0) < W * .05, okR = (y: number) => R[y] >= 0 && Math.abs(R[y] - r0) < W * .05; let nl = 0, nr = 0, any = 0, all = 0
  for (let y = top + (H * .16 | 0); y < top + H * .84; y++) { const a = okL(y), b = okR(y); all++; nl += +a; nr += +b; any += +(a || b) }
  if (nl < all * .33 || nr < all * .33 || any < all * .8) return null
  // where a pale can melted into a pale background, the side comes back from the rest of the body, following its taper
  const side = (A: number[], sign: number) => { const pt: number[][] = [], n = 14; for (let c = 0; c < n; c++) { const a = top + H * (.16 + .68 * c / n), b = top + H * (.16 + .68 * (c + 1) / n), v: number[] = []; for (let y = a | 0; y < b; y++) if (sign > 0 ? okL(y) : okR(y)) v.push(A[y] * sign); if (v.length > 2) { v.sort((p, q) => p - q); pt.push([(a + b) / 2, v[v.length * .3 | 0] * sign]) } }
    const sl: number[] = []; for (let i = 0; i < pt.length; i++) for (let j = i + 1; j < pt.length; j++) sl.push((pt[j][1] - pt[i][1]) / (pt[j][0] - pt[i][0])); const m = sl.length ? med(sl) : 0, k = med(pt.map(q => q[1] - m * q[0])); return (y: number) => m * y + k }
  const fl = side(L, 1), fr = side(R, -1)
  for (let y = top + (H * .14 | 0); y < top + H * .86; y++) { if (L[y] < 0 || L[y] > fl(y) + W * .012) L[y] = Math.round(fl(y)); if (R[y] < 0 || R[y] < fr(y) - W * .012) R[y] = Math.round(fr(y)) }
  // lid and base: both halves alike, so the side that melted is copied from the other one
  for (let y = top; y <= bot; y++) { if (y >= top + H * .14 && y < top + H * .86) continue; const c = (fl(y) + fr(y)) / 2, half = Math.min((fr(y) - fl(y)) / 2, Math.max(L[y] >= 0 ? c - L[y] : 0, R[y] >= 0 ? R[y] - c : 0)); if (half > W * .2) { L[y] = Math.round(c - half); R[y] = Math.round(c + half) } else L[y] = R[y] = -1 }
  for (let y = top; y <= bot; y++) if (L[y] < 0) { let a = y - 1, b = y; while (b <= bot && L[b] < 0) b++; if (a < top || b > bot) continue; for (let i = y; i < b; i++) { const t = (i - a) / (b - a); L[i] = Math.round(L[a] + (L[b] - L[a]) * t); R[i] = Math.round(R[a] + (R[b] - R[a]) * t) } y = b }   // rows that melted whole
  const cut = Math.max(.7, W * .005), s = 2, cw = r0 - l0 + 1 + 4, ch = H + 4, o = new Uint8Array(cw * ch * 4)
  const smooth = (A: number[], y: number) => { let t = 0, n = 0; for (let i = -s; i <= s; i++) { const v = A[Math.max(top, Math.min(bot, y + i))]; if (v >= 0) { t += v; n++ } } return n ? t / n : -1 }
  for (let y = 0; y < H; y++) { const yy = top + y, a = smooth(L, yy), b = smooth(R, yy); if (a < 0) continue
    const v = Math.min(1, (y + .2) / 1.6, (H - y - .8) / 1.6)
    for (let x = Math.max(l0 - 1, a | 0); x <= Math.min(r0 + 1, w - 1, Math.ceil(b)); x++) { const al = Math.max(0, Math.min(1, (x - a - cut) / 1.4, (b - x - cut) / 1.4, v)); if (al <= 0) continue
      const i = (yy * w + x) * 4, j = ((y + 2) * cw + (x - l0 + 2)) * 4; if (j < 0) continue; o[j] = d[i]; o[j + 1] = d[i + 1]; o[j + 2] = d[i + 2]; o[j + 3] = Math.round(al * 255) } }
  return { w: cw, h: ch, d: o }
}

/** The can straightened from its corners (in 0…1 of the photo: top-left, top-right, bottom-right, bottom-left) and cut with a can's outline. */
export function quad(p: Px, c: number[][], ratio: number): Px {
  const H = 1100, W = Math.round(H / ratio), o = new Uint8Array(W * H * 4), P = c.map(([x, y]) => [x * p.w, y * p.h])
  // projective map from the unit square to the four corners
  const [a, b, e, f] = P, dx1 = b[0] - e[0], dx2 = f[0] - e[0], dx3 = a[0] - b[0] + e[0] - f[0], dy1 = b[1] - e[1], dy2 = f[1] - e[1], dy3 = a[1] - b[1] + e[1] - f[1], det = dx1 * dy2 - dx2 * dy1 || 1
  const g = (dx3 * dy2 - dx2 * dy3) / det, h = (dx1 * dy3 - dx3 * dy1) / det, A = [b[0] - a[0] + g * b[0], f[0] - a[0] + h * f[0], a[0]], B = [b[1] - a[1] + g * b[1], f[1] - a[1] + h * f[1], a[1]]
  const ease = (t: number) => { t = Math.max(0, Math.min(1, t)); return t * t * (3 - 2 * t) }   // outline measured on studio photos: narrow lid, shoulder, straight body, short base
  for (let y = 0; y < H; y++) { const v = (y + .5) / H, inset = W * (.014 + .098 * (1 - ease((v - .04) / .085)) + .1 * (1 - ease((1 - v - .012) / .045)))
    for (let x = 0; x < W; x++) { const u = (x + .5) / W, side = Math.min(x + .5 - inset, W - x - .5 - inset); if (side <= 0) continue
      const curve = (1 - Math.pow(2 * u - 1, 2)) * .012 * H, vert = Math.min(y + 1 + curve - .012 * H, H - y + curve - .012 * H); if (vert <= 0) continue
      const z = g * u + h * v + 1, sx = Math.max(0, Math.min(p.w - 1.01, (A[0] * u + A[1] * v + A[2]) / z)), sy = Math.max(0, Math.min(p.h - 1.01, (B[0] * u + B[1] * v + B[2]) / z)), x0 = sx | 0, y0 = sy | 0, fx = sx - x0, fy = sy - y0, i = (y0 * p.w + x0) * 4, j = (y * W + x) * 4, n = p.w * 4
      for (let k = 0; k < 3; k++) o[j + k] = (p.d[i + k] * (1 - fx) + p.d[i + 4 + k] * fx) * (1 - fy) + (p.d[i + n + k] * (1 - fx) + p.d[i + n + 4 + k] * fx) * fy
      o[j + 3] = Math.round(255 * Math.min(1, side / 1.6, vert / 1.6)) } }
  return { w: W, h: H, d: o }
}
/** Moves rough sides onto the real edges of the can: near each one, the line with the strongest change of colour across it. */
export function snap(p: Px, c: number[][]): number[][] {
  const P = c.map(([x, y]) => [x * p.w, y * p.h]), W = (Math.hypot(P[1][0] - P[0][0], P[1][1] - P[0][1]) + Math.hypot(P[2][0] - P[3][0], P[2][1] - P[3][1])) / 2
  const g = (x: number, y: number, nx: number, ny: number) => { const q = (s: number) => (Math.max(0, Math.min(p.h - 1, Math.round(y + ny * s))) * p.w + Math.max(0, Math.min(p.w - 1, Math.round(x + nx * s)))) * 4, t = Math.max(1.5, W * .008), a = q(-t), b = q(t); return Math.min(120, Math.abs(p.d[a] - p.d[b]) + Math.abs(p.d[a + 1] - p.d[b + 1]) + Math.abs(p.d[a + 2] - p.d[b + 2])) }
  const fit = (a: number[], b: number[], from: number, to: number, reach: number) => { const len = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1, nx = -(b[1] - a[1]) / len, ny = (b[0] - a[0]) / len, st = Math.max(1, W * .006); let best = [0, 0], top = -1
    for (let u = -reach * W; u <= reach * W; u += st) for (let v = -reach * W; v <= reach * W; v += st) { let t = 0; for (let k = 0; k < 40; k++) { const f = from + (to - from) * k / 39, o = u + (v - u) * f; t += g(a[0] + (b[0] - a[0]) * f + nx * o, a[1] + (b[1] - a[1]) * f + ny * o, nx, ny) } t *= 1 - .25 * (Math.abs(u) + Math.abs(v)) / (2 * reach * W); if (t > top) { top = t; best = [u, v] } }
    return [[a[0] + nx * best[0], a[1] + ny * best[0]], [b[0] + nx * best[1], b[1] + ny * best[1]]] }
  const l = fit(P[0], P[3], .14, .86, .11), r = fit(P[1], P[2], .14, .86, .11)
  return [l[0], r[0], r[1], l[1]].map(([x, y]) => [x / p.w, y / p.h])
}
/** The can's own colour, for the light behind it: the strongest colour of its body, never too dark to see. */
export function tone(p: Px): string {
  const bins = new Map<number, number[]>()
  for (let y = p.h * .15 | 0; y < p.h * .85; y += 3) for (let x = 0; x < p.w; x += 3) { const i = (y * p.w + x) * 4; if (p.d[i + 3] < 250) continue; const [r, g, b] = [p.d[i], p.d[i + 1], p.d[i + 2]], mx = Math.max(r, g, b), mn = Math.min(r, g, b), sat = mx ? (mx - mn) / mx : 0; if (sat < .35 || mx < 70) continue
    const hue = mx === r ? ((g - b) / (mx - mn) + 6) % 6 : mx === g ? (b - r) / (mx - mn) + 2 : (r - g) / (mx - mn) + 4, k = Math.round(hue * 2) % 12, v = bins.get(k) || [0, 0, 0, 0]; const q = sat * mx / 255; v[0] += r * q; v[1] += g * q; v[2] += b * q; v[3] += q; bins.set(k, v) }
  const best = [...bins.values()].sort((a, b) => b[3] - a[3])[0]; if (!best || best[3] < p.w * p.h / 9 * .02) return '#b9c7cf'   // a silver or white can: cool light
  let c = best.slice(0, 3).map(v => v / best[3]); const m = Math.max(...c), up = m < 190 ? 190 / m : 1; return '#' + c.map(v => Math.min(255, Math.round(v * up)).toString(16).padStart(2, '0')).join('')
}
