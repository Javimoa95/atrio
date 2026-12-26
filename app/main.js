// ATRIO for Windows: the hub (localhost:18800) in its own app window, with a tray icon,
// a global hotkey, native notifications and "start with Windows".
const { app, BrowserWindow, Tray, Menu, globalShortcut, Notification, shell, ipcMain, session } = require("electron");
const path = require("path");
const http = require("http");
const { spawn } = require("child_process");

const HUB = "http://localhost:18800/";
const HUB_ORIGIN = "http://localhost:18800";
const HUB_DIR = path.join(app.getPath("home"), "Documents", "Codex", "VisionClaude", "hub");
const HOTKEY = "Control+Alt+O";
const ICON = path.join(__dirname, "icon.ico");

app.setAppUserModelId("com.example.origen");
if (!app.requestSingleInstanceLock()) { app.quit(); return; }

let win = null, tray = null, quitting = false;
const startHidden = process.argv.includes("--hidden");   // used when starting with Windows

function ping() {
  return new Promise(resolve => {
    const req = http.get(HUB, { timeout: 6000 }, res => { res.resume(); resolve(res.statusCode === 200); });
    req.on("error", () => resolve(false));
    req.on("timeout", () => { req.destroy(); resolve(false); });
  });
}

// Start the hub server if it is not running (run-hub.cmd keeps it alive and restarts it after errors)
// Is something already listening on the hub port? (a slow hub still counts as running)
function portOpen() {
  return new Promise(resolve => {
    const s = require("net").connect(18800, "127.0.0.1");
    s.setTimeout(1500);
    s.once("connect", () => { s.destroy(); resolve(true); });
    s.once("error", () => resolve(false));
    s.once("timeout", () => { s.destroy(); resolve(false); });
  });
}
async function ensureHub() {
  if (await ping()) return true;
  if (!(await portOpen()))
    // Through a hidden wscript launcher, so the loop's helper programs never pop up a console window
    spawn("wscript.exe", ["//B", "//Nologo", path.join(HUB_DIR, "run-hub-hidden.vbs")], { cwd: HUB_DIR, detached: true, stdio: "ignore", windowsHide: true }).unref();
  for (let i = 0; i < 60; i++) { await new Promise(r => setTimeout(r, 500)); if (await ping()) return true; }
  return false;
}

const splash = msg => "data:text/html;charset=utf-8," + encodeURIComponent(`<!doctype html><body style="margin:0;background:#0a0403;color:#ffe6d8;font:15px Segoe UI,system-ui;display:grid;place-items:center;height:100vh">
  <div style="text-align:center"><div style="width:64px;height:64px;margin:0 auto 18px;border-radius:50%;border:3px solid #ff7a30;border-top-color:transparent;animation:s 1s linear infinite"></div>
  <div style="letter-spacing:.35em;font-weight:700">ATRIO</div><div style="opacity:.6;margin-top:8px">${msg}</div></div>
  <style>@keyframes s{to{transform:rotate(360deg)}}</style>`);

async function loadHub() {
  if (!win) return;
  win.loadURL(splash("Arrancando el hub…"));
  if (await ensureHub()) win.loadURL(HUB);
  else win.loadURL(splash("El hub no arranca. Reintentando…")), setTimeout(loadHub, 5000);
}

function showWin() {
  if (!win) return createWindow();
  if (win.isMinimized()) win.restore();
  win.show(); win.focus();
}
function toggleWin() { if (win && win.isVisible() && win.isFocused()) win.hide(); else showWin(); }

function createWindow() {
  win = new BrowserWindow({
    width: 1600, height: 900, minWidth: 1000, minHeight: 640,
    show: false, backgroundColor: "#0a0403", title: "ATRIO", icon: ICON, autoHideMenuBar: true,
    webPreferences: { preload: path.join(__dirname, "preload.js"), contextIsolation: true, sandbox: true, nodeIntegration: false, spellcheck: false },
  });
  win.removeMenu();
  win.once("ready-to-show", () => { if (!startHidden) { win.setFullScreen(true); win.show(); } });

  // Only the hub runs inside the app; any other link opens in the normal browser
  win.webContents.on("will-navigate", (e, url) => {
    if (url.startsWith(HUB_ORIGIN + "/") || url.startsWith("data:")) return;
    e.preventDefault();
    if (/^https?:\/\//.test(url)) shell.openExternal(url);
  });
  win.webContents.setWindowOpenHandler(({ url }) => { if (/^https?:\/\//.test(url)) shell.openExternal(url); return { action: "deny" }; });
  win.webContents.on("did-fail-load", (_e, code, _d, url) => { if (code !== -3 && url.startsWith(HUB_ORIGIN)) setTimeout(loadHub, 3000); });
  win.webContents.on("render-process-gone", () => setTimeout(loadHub, 1000));

  // Keys: F11 full screen, F5 / Ctrl+R reload, Ctrl+Shift+I dev tools
  win.webContents.on("before-input-event", (e, i) => {
    if (i.type !== "keyDown") return;
    if (i.key === "F11") { win.setFullScreen(!win.isFullScreen()); e.preventDefault(); }
    else if (i.key === "F5" || (i.control && i.key.toLowerCase() === "r")) { win.webContents.reload(); e.preventDefault(); }
    else if (i.control && i.shift && i.key.toLowerCase() === "i") { win.webContents.toggleDevTools(); e.preventDefault(); }
  });

  // The X hides to the tray; the hub and services keep running. "Salir" in the tray quits.
  win.on("close", e => { if (!quitting) { e.preventDefault(); win.setFullScreen(false); win.hide(); } });
  win.on("closed", () => { win = null; });
  loadHub();
}

function startsWithWindows() { return app.getLoginItemSettings({ args: ["--hidden"] }).openAtLogin; }
function buildTray() {
  tray = new Tray(path.join(__dirname, "tray.png"));
  tray.setToolTip(`ATRIO · ${HOTKEY.replace("Control", "Ctrl")} para abrir`);
  const menu = () => Menu.buildFromTemplate([
    { label: "Abrir ATRIO", click: showWin },
    { label: "📱 Vincular móvil…", click: () => { showWin(); win?.webContents.send("origen:cmd", "pair"); } },
    { label: "Recargar", click: () => win?.webContents.reload() },
    { type: "separator" },
    { label: "Iniciar con Windows", type: "checkbox", checked: startsWithWindows(), click: m => { app.setLoginItemSettings({ openAtLogin: m.checked, args: ["--hidden"] }); tray.setContextMenu(menu()); } },
    { type: "separator" },
    { label: "Salir (el hub sigue funcionando)", click: () => { quitting = true; app.quit(); } },
  ]);
  tray.setContextMenu(menu());
  tray.on("click", toggleWin);
}

// ── Page ↔ app bridge (see preload.js). Only the hub page may use it. ──
const fromHub = e => (e.senderFrame?.url || "").startsWith(HUB_ORIGIN + "/");
ipcMain.on("origen:hide", e => { if (fromHub(e)) { win?.setFullScreen(false); win?.hide(); } });
ipcMain.on("origen:quit", e => { if (fromHub(e)) { quitting = true; app.quit(); } });
ipcMain.on("origen:notify", (e, title, body) => {
  if (!fromHub(e) || !Notification.isSupported()) return;
  const n = new Notification({ title: String(title).slice(0, 120), body: String(body).slice(0, 300), icon: ICON, silent: false });
  n.on("click", showWin); n.show();
});

app.on("second-instance", showWin);
app.whenReady().then(() => {
  // Microphone (dictation) only for the hub page; everything else is refused
  session.defaultSession.setPermissionRequestHandler((wc, perm, cb, details) => cb((perm === "media" || perm === "clipboard-sanitized-write") && (details.requestingUrl || "").startsWith(HUB_ORIGIN)));
  session.defaultSession.setPermissionCheckHandler((wc, perm, origin) => (perm === "media" || perm === "clipboard-sanitized-write") && String(origin).startsWith(HUB_ORIGIN));
  buildTray();
  createWindow();
  if (!globalShortcut.register(HOTKEY, toggleWin)) console.warn("hotkey taken:", HOTKEY);
});
app.on("will-quit", () => globalShortcut.unregisterAll());
app.on("window-all-closed", e => e.preventDefault?.());   // keep living in the tray
