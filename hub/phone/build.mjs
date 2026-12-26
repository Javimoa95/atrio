// Puts the phone engine into the two pages that use it, and a date stamp into all four. Run after changing engine.ts or a *-core.ts:
//   bun phone/build.mjs [folder with the pages, default ../ui]
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
const ui = process.argv[2] || join(import.meta.dir, '..', 'ui')
const b = await Bun.build({ entrypoints: [join(import.meta.dir, 'engine.ts')], target: 'browser', minify: true, format: 'iife' })
if (!b.success) { console.error(b.logs); process.exit(1) }
const js = (await b.outputs[0].text()).trim().replaceAll('</script', '<\\/script'), stamp = new Date().toLocaleString('sv-SE', { timeZone: 'UTC' }).replace(/\D/g, '').slice(0, 12)
for (const f of ['sistemas', 'trabajo', 'banca', 'ocio']) {
  const p = join(ui, f + '.html'); let t = readFileSync(p, 'utf8').replace(/<meta name="origen-v"[^>]*>/, '').replace(/<script id="phone">[\s\S]*?<\/script>/, '')
  if (t.indexOf('<head>') < 0 || t.indexOf('<head>') > 200) throw new Error(f + ': <head>')   // the first one is the page's own (mail templates have theirs)
  t = t.replace('<head>', () => `<head><meta name="origen-v" content="${stamp}">` + (f === 'trabajo' || f === 'ocio' ? `<script id="phone">${js}</script>` : ''))
  writeFileSync(p, t); console.log(f, stamp, t.length)
}
