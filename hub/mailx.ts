// ATRIO · Correo: real mail accounts (Gmail, iCloud, Outlook, Yahoo or any IMAP server) for the Trabajo hub.
// Read, search, folders (real server folders), move, flag, delete (to the account's trash) and send.
//
// Safety:
//  - each account uses an app password the user creates and types in ATRIO themselves;
//  - passwords stay in hub/data/mail-accounts.json on this PC and are never sent back to any page;
//  - reached from the phone only through VisionClaude's token-checked /app/* allowlist (hub/phone-routes.json).
import { ImapFlow } from 'imapflow'
import nodemailer from 'nodemailer'
import MailComposer from 'nodemailer/lib/mail-composer'
import { simpleParser } from 'mailparser'
import { readFileSync, writeFileSync, existsSync } from 'node:fs'
import { join } from 'node:path'

type Acc = { id: string; email: string; label: string; provider: string; pass: string; imap: { host: string; port: number }; smtp: { host: string; port: number }; color: string; added: number }
const PRESETS: Record<string, { name: string; imap: { host: string; port: number }; smtp: { host: string; port: number }; help: string; url?: string }> = {
  gmail: { name: 'Gmail', imap: { host: 'imap.gmail.com', port: 993 }, smtp: { host: 'smtp.gmail.com', port: 465 }, help: 'Necesita la verificación en 2 pasos activada. Crea una contraseña de aplicación y pégala aquí.', url: 'https://myaccount.google.com/apppasswords' },
  icloud: { name: 'iCloud', imap: { host: 'imap.mail.me.com', port: 993 }, smtp: { host: 'smtp.mail.me.com', port: 587 }, help: 'En account.apple.com → Inicio de sesión y seguridad → Contraseñas específicas de apps → crea una.', url: 'https://account.apple.com/account/manage' },
  outlook: { name: 'Outlook / Hotmail', imap: { host: 'outlook.office365.com', port: 993 }, smtp: { host: 'smtp-mail.outlook.com', port: 587 }, help: 'En tu cuenta Microsoft → Seguridad → Opciones avanzadas → Contraseñas de aplicación.', url: 'https://account.live.com/proofs/AppPassword' },
  yahoo: { name: 'Yahoo', imap: { host: 'imap.mail.yahoo.com', port: 993 }, smtp: { host: 'smtp.mail.yahoo.com', port: 465 }, help: 'En Yahoo → Seguridad de la cuenta → Generar contraseña de aplicación.', url: 'https://login.yahoo.com/account/security' },
}
const COLORS = ['#7fb8ff', '#ff8a65', '#7be3b5', '#c49bff', '#ffd166', '#ff6fa8']

let FILE = '', event: (src: string, txt: string, lvl?: string) => void = () => {}
let accs: Acc[] = []
const load = () => { try { accs = JSON.parse(readFileSync(FILE, 'utf8')) } catch { accs = [] } }
const save = () => writeFileSync(FILE, JSON.stringify(accs, null, 1))
export function init(dataDir: string, ev: typeof event) { FILE = join(dataDir, 'mail-accounts.json'); event = ev; if (existsSync(FILE)) load() }
const pub = (a: Acc) => ({ id: a.id, email: a.email, label: a.label, provider: a.provider, providerName: PRESETS[a.provider]?.name ?? 'IMAP', color: a.color, error: errs[a.id] })
export const hasAccounts = () => accs.length > 0

// ── IMAP connections: one per account, kept open 4 min after the last use ──
const pool: Record<string, { c: ImapFlow; t?: ReturnType<typeof setTimeout>; ready: Promise<ImapFlow> }> = {}
const errs: Record<string, string | undefined> = {}
function mk(a: { email: string; pass: string; imap: { host: string; port: number } }) {
  return new ImapFlow({ host: a.imap.host, port: a.imap.port, secure: a.imap.port === 993, auth: { user: a.email, pass: a.pass }, logger: false, socketTimeout: 60000 })
}
async function conn(a: Acc): Promise<ImapFlow> {
  let p = pool[a.id]
  if (p && !p.c.usable) { try { p.c.close() } catch {} delete pool[a.id]; p = undefined as any }
  if (!p) {
    const c = mk(a)
    c.on('error', () => {}); c.on('close', () => { if (pool[a.id]?.c === c) delete pool[a.id] })
    p = pool[a.id] = { c, ready: c.connect().then(() => { errs[a.id] = undefined; return c }).catch((e: any) => { delete pool[a.id]; errs[a.id] = nice(e); throw new Error(errs[a.id]) }) }
  }
  clearTimeout(p.t); const me = p
  me.t = setTimeout(() => { me.c.logout().catch(() => {}); if (pool[a.id] === me) delete pool[a.id] }, 240_000)
  return p.ready
}
function nice(e: any): string {
  const m = String(e?.responseText || e?.message || e)
  if (/auth|credentials|login|password|LOGIN failed|Invalid/i.test(m)) return 'El correo o la contraseña de aplicación no son válidos'
  if (/ENOTFOUND|ECONNREFUSED|timeout|ETIMEDOUT/i.test(m)) return 'No llego al servidor de correo'
  return m.slice(0, 160)
}
const acc = (id: string) => { const a = accs.find(x => x.id === id); if (!a) throw new Error('Cuenta no encontrada'); return a }

// folder list with the special folders first (Entrada, Enviados, Borradores, Spam, Papelera), then the user's own
const ORDER = ['\\Inbox', '\\Flagged', '\\Sent', '\\Drafts', '\\Archive', '\\All', '\\Junk', '\\Trash']
const SPECIAL_NAME: Record<string, string> = { '\\Inbox': 'Entrada', '\\Sent': 'Enviados', '\\Drafts': 'Borradores', '\\Junk': 'Spam', '\\Trash': 'Papelera', '\\Archive': 'Archivo', '\\All': 'Todos', '\\Flagged': 'Destacados' }
async function folders(a: Acc) {
  const c = await conn(a)
  const list = await c.list()
  const out = list.filter(f => !f.flags?.has('\\Noselect') && !f.flags?.has('\\NonExistent')).map(f => {
    const su = f.path.toUpperCase() === 'INBOX' ? '\\Inbox' : (f.specialUse || '')
    return { path: f.path, name: SPECIAL_NAME[su] || f.name, special: su || undefined, own: !su && !/^\[Gmail\]/i.test(f.path) }
  })
  return out.sort((x, y) => (x.special ? ORDER.indexOf(x.special) : 99) - (y.special ? ORDER.indexOf(y.special) : 99) || x.name.localeCompare(y.name, 'es'))
}
async function specialPath(a: Acc, su: string) { return (await folders(a)).find(f => f.special === su)?.path }

function addr(x: any) { const v = x?.[0]; return { name: v?.name || v?.address || '', email: v?.address || '' } }
function row(a: Acc, folder: string, m: any) {
  const f = addr(m.envelope?.from)
  return { acc: a.id, folder, uid: m.uid, from: f.name, email: f.email, to: (m.envelope?.to || []).map((t: any) => t.address).join(', '), subject: m.envelope?.subject || '(sin asunto)',
    at: +new Date(m.internalDate || m.envelope?.date || 0), unread: !m.flags?.has('\\Seen'), starred: m.flags?.has('\\Flagged'), attach: hasAttach(m.bodyStructure), color: a.color }
}
function hasAttach(b: any): boolean { if (!b) return false; if (b.disposition === 'attachment') return true; return (b.childNodes || []).some(hasAttach) }

async function list(a: Acc, folder: string, q: string, page: number, per = 40) {
  const c = await conn(a)
  const lock = await c.getMailboxLock(folder)
  try {
    let uids: number[] = []
    if (q) {
      const r = await c.search(a.provider === 'gmail' ? { gmraw: q } : { or: [{ subject: q }, { from: q }, { body: q }] } as any, { uid: true })
      uids = (r || []).sort((x, y) => y - x)
    } else {
      const n = (c.mailbox as any)?.exists || 0
      if (!n) return { messages: [], more: false }
      const hi = n - page * per, lo = Math.max(1, hi - per + 1)
      if (hi < 1) return { messages: [], more: false }
      const out: any[] = []
      for await (const m of c.fetch(`${lo}:${hi}`, { uid: true, envelope: true, flags: true, internalDate: true, bodyStructure: true })) out.push(row(a, folder, m))
      return { messages: out.sort((x, y) => y.at - x.at), more: lo > 1 }
    }
    const slice = uids.slice(page * per, page * per + per)
    const out: any[] = []
    if (slice.length) for await (const m of c.fetch(slice.join(','), { uid: true, envelope: true, flags: true, internalDate: true, bodyStructure: true }, { uid: true })) out.push(row(a, folder, m))
    return { messages: out.sort((x, y) => y.at - x.at), more: uids.length > (page + 1) * per }
  } finally { lock.release() }
}

function cleanHtml(h: string) {
  return h.replace(/<script[\s\S]*?<\/script>/gi, '').replace(/<(iframe|object|embed|form)[\s\S]*?<\/\1>/gi, '').replace(/\son\w+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)/gi, '')
    .replace(/javascript:/gi, '')
}
async function message(a: Acc, folder: string, uid: number) {
  const c = await conn(a)
  const lock = await c.getMailboxLock(folder)
  try {
    const dl = await c.download(String(uid), undefined, { uid: true })
    const p = await simpleParser(dl.content)
    await c.messageFlagsAdd(String(uid), ['\\Seen'], { uid: true }).catch(() => {})
    const f = p.from?.value?.[0]
    return { acc: a.id, folder, uid, subject: p.subject || '(sin asunto)', from: f?.name || f?.address || '', email: f?.address || '', at: +(p.date || 0),
      to: (Array.isArray(p.to) ? p.to : p.to ? [p.to] : []).flatMap(t => t.value.map(v => v.address)).filter(Boolean).join(', '),
      cc: (Array.isArray(p.cc) ? p.cc : p.cc ? [p.cc] : []).flatMap(t => t.value.map(v => v.address)).filter(Boolean).join(', '),
      messageId: p.messageId, references: p.references, text: p.text || '', html: p.html ? cleanHtml(p.html) : '',
      files: (p.attachments || []).filter(x => x.contentDisposition !== 'inline').map(x => ({ name: x.filename || 'adjunto', size: x.size, type: x.contentType })) }
  } finally { lock.release() }
}

async function send(a: Acc, b: any) {
  const to = String(b.to || '').trim(); if (!to) throw new Error('Falta el destinatario')
  const mail: any = { from: { name: b.fromName || a.label || a.email, address: a.email }, to, cc: b.cc || undefined, bcc: b.bcc || undefined, subject: String(b.subject || ''), text: String(b.text || '') }
  if (b.inReplyTo) { mail.inReplyTo = b.inReplyTo; mail.references = [].concat(b.references || [], b.inReplyTo) }
  const raw = await new MailComposer(mail).compile().build()
  const t = nodemailer.createTransport({ host: a.smtp.host, port: a.smtp.port, secure: a.smtp.port === 465, auth: { user: a.email, pass: a.pass } })
  const envelope = { from: a.email, to: [to, b.cc, b.bcc].filter(Boolean).join(',').split(/[,;]/).map(s => s.trim()).filter(Boolean) }
  await t.sendMail({ envelope, raw })
  if (a.provider !== 'gmail') {   // Gmail files sent mail itself; the others need a copy in Enviados
    try { const sent = await specialPath(a, '\\Sent'); if (sent) await (await conn(a)).append(sent, raw, ['\\Seen']) } catch {}
  }
  event('correo', `correo enviado desde ${a.email}`, 'info')
}

const J = (x: any, s = 200) => Response.json(x, { status: s })
export async function handle(req: Request, url: URL, body: any): Promise<Response | null> {
  const p = url.pathname
  if (!p.startsWith('/api/mailx/')) return null
  const sub = p.slice('/api/mailx'.length), g = (k: string) => url.searchParams.get(k) || ''
  try {
    if (sub === '/accounts' && req.method === 'GET') return J({ accounts: accs.map(pub), providers: Object.entries(PRESETS).map(([id, v]) => ({ id, name: v.name, help: v.help, url: v.url })) })
    if (sub === '/accounts/add' && req.method === 'POST') {
      const email = String(body.email || '').trim().toLowerCase(), pass = String(body.pass || '').replace(/\s+/g, ''), prov = String(body.provider || '')
      if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email) || !pass) return J({ error: 'Escribe el correo y la contraseña de aplicación' }, 400)
      if (accs.some(x => x.email === email)) return J({ error: 'Esa cuenta ya está añadida' }, 400)
      const pre = PRESETS[prov]
      const imap = pre?.imap ?? { host: String(body.imapHost || ''), port: +body.imapPort || 993 }, smtp = pre?.smtp ?? { host: String(body.smtpHost || ''), port: +body.smtpPort || 465 }
      if (!imap.host || !smtp.host) return J({ error: 'Faltan los servidores IMAP y SMTP' }, 400)
      const test = mk({ email, pass, imap })
      test.on('error', () => {})
      try { await test.connect(); await test.logout() } catch (e) { return J({ error: nice(e) }, 400) }
      try { await nodemailer.createTransport({ host: smtp.host, port: smtp.port, secure: smtp.port === 465, auth: { user: email, pass } }).verify() } catch (e) { return J({ error: 'Lee bien, pero no puede enviar: ' + nice(e) }, 400) }
      const a: Acc = { id: Math.random().toString(36).slice(2, 10), email, pass, label: String(body.label || '').trim() || email.split('@')[0], provider: pre ? prov : 'imap', imap, smtp, color: COLORS[accs.length % COLORS.length], added: Date.now() }
      accs.push(a); save(); event('correo', `cuenta de correo añadida: ${email}`, 'ok')
      return J({ ok: true, account: pub(a) })
    }
    if (sub === '/accounts/remove' && req.method === 'POST') {
      const a = acc(body.id); pool[a.id]?.c.logout().catch(() => {}); delete pool[a.id]
      accs = accs.filter(x => x.id !== a.id); save(); event('correo', `cuenta de correo quitada: ${a.email}`, 'info'); return J({ ok: true })
    }
    if (sub === '/folders' && req.method === 'GET') return J({ folders: await folders(acc(g('acc'))) })
    if (sub === '/list' && req.method === 'GET') {
      const page = +g('page') || 0, q = g('q').slice(0, 200)
      if (g('acc') === 'all') {   // unified inbox: every account's Entrada, newest first
        const rs = await Promise.allSettled(accs.map(a => list(a, 'INBOX', q, page, 25)))
        const ms = rs.flatMap(r => r.status === 'fulfilled' ? r.value.messages : []).sort((x, y) => y.at - x.at)
        return J({ messages: ms, more: rs.some(r => r.status === 'fulfilled' && r.value.more), errors: accs.filter((_, i) => rs[i].status === 'rejected').map(a => ({ email: a.email, error: errs[a.id] })) })
      }
      return J(await list(acc(g('acc')), g('folder') || 'INBOX', q, page))
    }
    if (sub === '/msg' && req.method === 'GET') return J(await message(acc(g('acc')), g('folder') || 'INBOX', +g('uid')))
    if (sub === '/send' && req.method === 'POST') { await send(acc(body.acc), body); return J({ ok: true }) }
    if (req.method === 'POST' && ['/move', '/flag', '/delete'].includes(sub)) {
      const a = acc(body.acc), c = await conn(a), folder = String(body.folder || 'INBOX'), uid = String(+body.uid)
      const lock = await c.getMailboxLock(folder)
      try {
        if (sub === '/move') await c.messageMove(uid, String(body.to), { uid: true })
        if (sub === '/flag') {
          for (const [k, fl] of [['seen', '\\Seen'], ['starred', '\\Flagged']] as const) if (typeof body[k] === 'boolean') await (body[k] ? c.messageFlagsAdd(uid, [fl], { uid: true }) : c.messageFlagsRemove(uid, [fl], { uid: true }))
        }
        if (sub === '/delete') {
          lock.release()
          const trash = await specialPath(a, '\\Trash')
          const l2 = await c.getMailboxLock(folder)
          try { if (trash && trash !== folder) await c.messageMove(uid, trash, { uid: true }); else await c.messageDelete(uid, { uid: true }) } finally { l2.release() }
          return J({ ok: true })
        }
      } finally { try { lock.release() } catch {} }
      return J({ ok: true })
    }
    if (req.method === 'POST' && sub === '/folder/create') {
      const a = acc(body.acc), name = String(body.name || '').trim().replace(/[\\/]/g, '-').slice(0, 60); if (!name) return J({ error: 'Pon un nombre' }, 400)
      await (await conn(a)).mailboxCreate(name); return J({ ok: true, path: name })
    }
    if (req.method === 'POST' && sub === '/folder/rename') {
      const a = acc(body.acc), f = (await folders(a)).find(x => x.path === body.path); if (!f?.own) return J({ error: 'Esa carpeta no se puede renombrar' }, 400)
      await (await conn(a)).mailboxRename(f.path, String(body.name || '').trim().replace(/[\\/]/g, '-').slice(0, 60)); return J({ ok: true })
    }
    if (req.method === 'POST' && sub === '/folder/delete') {
      const a = acc(body.acc), f = (await folders(a)).find(x => x.path === body.path); if (!f?.own) return J({ error: 'Esa carpeta no se puede borrar' }, 400)
      await (await conn(a)).mailboxDelete(f.path); return J({ ok: true })
    }
  } catch (e: any) { return J({ error: nice(e) }, 500) }
  return J({ error: 'not found' }, 404)
}

// ── Orders & packages (Banca): recent shop / shipping mails from every account, read-only ──
const ORDER_WORDS = ['pedido', 'envío', 'enviado', 'entrega', 'entregado', 'reparto', 'seguimiento', 'order', 'shipped', 'delivered', 'delivery', 'tracking', 'paquete', 'compra']
export async function recentOrderMails(days = 45, max = 80) {
  const since = new Date(Date.now() - days * 864e5), out: any[] = [], errors: any[] = []
  await Promise.all(accs.map(async (a) => {
    try {
      const c = await conn(a)
      const lock = await c.getMailboxLock('INBOX')
      try {
        const crit: any = a.provider === 'gmail'
          ? { gmraw: `newer_than:${days}d (category:purchases OR subject:(${ORDER_WORDS.join(' OR ')}))` }
          : { since, or: ORDER_WORDS.slice(0, 10).map(w => ({ subject: w })) }
        const uids = ((await c.search(crit, { uid: true })) || []).sort((x, y) => y - x).slice(0, max)
        if (!uids.length) return
        for await (const m of c.fetch(uids.join(','), { uid: true, envelope: true, internalDate: true, source: { start: 0, maxLength: 120000 } } as any, { uid: true })) {
          let text = ''
          try { const p = await simpleParser(m.source as any); text = (p.text || String(p.html || '').replace(/<[^>]+>/g, ' ')).replace(/\s+/g, ' ').slice(0, 6000) } catch {}
          const f = addr(m.envelope?.from)
          out.push({ acc: a.id, uid: m.uid, from: f.name, email: f.email, subject: m.envelope?.subject || '', at: +new Date(m.internalDate || m.envelope?.date || 0), text })
        }
      } finally { lock.release() }
    } catch (e: any) { errors.push({ email: a.email, error: nice(e) }) }
  }))
  return { mails: out.sort((x, y) => y.at - x.at), errors }
}
