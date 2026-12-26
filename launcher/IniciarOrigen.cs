// Iniciar ATRIO: starts everything the ATRIO app needs, shows each piece coming up, and reminds you to accept the
// Claude Code prompt yourself (Termius). It never accepts that prompt for you. Closing this window stops nothing.
// --login: opened by Windows at sign-in, where ATRIO HUB is already starting the hub; waits 30 s before starting it itself
// Build: launcher\build.cmd (uses the C# compiler that comes with Windows)
using System; using System.Collections.Generic; using System.Diagnostics; using System.Drawing; using System.Drawing.Drawing2D; using System.Drawing.Text;
using System.IO; using System.Net; using System.Net.Sockets; using System.Runtime.InteropServices; using System.ServiceProcess; using System.Threading; using System.Web.Script.Serialization; using System.Windows.Forms;
using System.Reflection;
[assembly: AssemblyTitle("Iniciar ATRIO")] [assembly: AssemblyProduct("ATRIO")] [assembly: AssemblyVersion("1.0.0.0")]

enum St { Wait, Ok, You, Bad }
class Row { public string Name, Info; public St S; public Row(string n, string i) { Name = n; Info = i; S = St.Wait; } }

class Launcher : Form {
  [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
  [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int s);
  [DllImport("user32.dll")] static extern bool ReleaseCapture();
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  static readonly string Vc = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), @"Codex\VisionClaude");
  static string Docs { get { return Directory.Exists(Vc) ? Vc : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), @"Documents\Codex\VisionClaude"); } }
  readonly Row hub = new Row("Hub", "El centro de todo"), jarvis = new Row("JARVIS", "Voz, avisos, calendario y notas"), tunnel = new Row("Túnel", "Para llegar desde fuera de casa"),
    ssh = new Row("Termius", "Tailscale y SSH"), cine = new Row("Cine", "Jellyfin"), vc = new Row("VisionClaude", "Conecta la app del iPhone");
  readonly Row[] rows; readonly DateTime t0 = DateTime.Now; DateTime hubAt = DateTime.MinValue; bool login; DateTime hubTry = DateTime.MinValue; bool hubLaunched, busy, reminded, done, demo; readonly HashSet<string> asked = new HashSet<string>();
  readonly System.Windows.Forms.Timer poll = new System.Windows.Forms.Timer(), anim = new System.Windows.Forms.Timer(); float k = 1; int spin; string hover = ""; readonly Dictionary<string, RectangleF> hot = new Dictionary<string, RectangleF>();

  Launcher() {
    rows = new[] { hub, jarvis, tunnel, ssh, cine, vc };
    Text = "Iniciar ATRIO"; FormBorderStyle = FormBorderStyle.None; StartPosition = FormStartPosition.Manual; DoubleBuffered = true; BackColor = Color.FromArgb(12, 18, 42);
    using (var g = Graphics.FromHwnd(IntPtr.Zero)) k = g.DpiX / 96f;
    try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
    Fit(); var wa = Screen.PrimaryScreen.WorkingArea; Location = new Point(wa.X + (wa.Width - Width) / 2, wa.Y + Math.Max(0, (wa.Height - Height) / 2 - (int)(60 * k)));
    poll.Interval = 2000; poll.Tick += delegate { Check(); }; anim.Interval = 40; anim.Tick += delegate { spin = (spin + 12) % 360; if (Array.Exists(rows, r => r.S == St.Wait)) Invalidate(); };
    MouseMove += delegate(object o, MouseEventArgs e) { string h = At(e.Location); if (h != hover) { hover = h; Cursor = h == "" ? Cursors.Default : Cursors.Hand; Invalidate(); } };
    MouseDown += delegate(object o, MouseEventArgs e) { if (e.Button == MouseButtons.Left && At(e.Location) == "") { ReleaseCapture(); SendMessage(Handle, 0xA1, (IntPtr)2, IntPtr.Zero); } };
    MouseClick += delegate(object o, MouseEventArgs e) { Click(At(e.Location)); };
    KeyPreview = true; KeyDown += delegate(object o, KeyEventArgs e) { if (e.KeyCode == Keys.Escape) Close(); };
  }
  protected override void OnHandleCreated(EventArgs e) { base.OnHandleCreated(e); int round = 2; try { DwmSetWindowAttribute(Handle, 33, ref round, 4); } catch { } }
  protected override void OnShown(EventArgs e) { base.OnShown(e); if (demo) return; anim.Start(); poll.Start(); Check(); }
  string At(Point p) { foreach (var h in hot) if (h.Value.Contains(p)) return h.Key; return ""; }
  bool NeedsYou { get { return vc.S == St.You; } }
  void Fit() { int h = NeedsYou ? 712 : done ? 566 : 500; var s = new Size((int)(440 * k), (int)(h * k)); if (s != Size) { Size = s; Invalidate(); } }

  // ── state ──
  static bool Port(int p) { try { using (var c = new TcpClient()) { var a = c.BeginConnect("127.0.0.1", p, null, null); return a.AsyncWaitHandle.WaitOne(700) && c.Connected; } } catch { return false; } }
  static bool? Service(string n) { try { using (var s = new ServiceController(n)) return s.Status == ServiceControllerStatus.Running; } catch { return null; } }
  static string Hub(string path, string method, string body) {   // only ever talks to this PC
    var r = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:18800" + path); r.Proxy = null; r.Method = method; r.Timeout = 9000; r.Headers["x-hub-key"] = File.ReadAllText(Path.Combine(Docs, @"hub\.hub-key")).Trim();
    if (method == "POST") { r.ContentType = "application/json"; using (var w = new StreamWriter(r.GetRequestStream())) w.Write(body ?? "{}"); }
    using (var a = r.GetResponse()) using (var s = new StreamReader(a.GetResponseStream())) return s.ReadToEnd();
  }
  static object Get(object o, string key) { var d = o as Dictionary<string, object>; object v; return d != null && d.TryGetValue(key, out v) ? v : null; }
  static bool Yes(object o) { return o is bool && (bool)o; }
  void Set(Row r, St s, string info) { r.S = s; r.Info = info; }
  void Check() {
    if (busy) return; busy = true;
    ThreadPool.QueueUserWorkItem(delegate { try { Look(); } catch (Exception) { } busy = false; try { BeginInvoke((Action)After); } catch { } });
  }
  double Age(DateTime t) { return (DateTime.Now - t).TotalSeconds; }
  void Look() {
    bool? ts = Service("Tailscale"), sd = Service("sshd"); bool late = Age(t0) > (login ? 180 : 90);
    Set(ssh, ts == true && sd == true ? St.Ok : late ? St.Bad : St.Wait, ts == true && sd == true ? "Listo para conectar" : ts != true ? "Tailscale no está en marcha: ábrelo" : "SSH no está en marcha");
    bool jf = Port(8096); Set(cine, jf ? St.Ok : late ? St.Bad : St.Wait, jf ? "Películas y series listas" : late ? "Jellyfin no responde (arranca con Windows)" : "Arrancando con Windows…");
    if (!Port(18800)) {
      hubAt = DateTime.MinValue; if (!hubLaunched && (!login || Age(t0) > 30)) { hubLaunched = true; hubTry = DateTime.Now; Start("wscript.exe", "//B //Nologo \"" + Path.Combine(Docs, @"hub\run-hub-hidden.vbs") + "\""); }
      bool dead = hubLaunched && Age(hubTry) > 45; Set(hub, dead ? St.Bad : St.Wait, dead ? "No arranca: mira hub\\logs" : "Arrancando…"); foreach (var r in new[] { jarvis, tunnel, vc }) Set(r, St.Wait, "Esperando al hub…"); return;
    }
    if (hubAt == DateTime.MinValue) hubAt = DateTime.Now;
    object sv; try { sv = Get(new JavaScriptSerializer { MaxJsonLength = 50000000 }.DeserializeObject(Hub("/api/status", "GET", null)), "services"); } catch { Set(hub, Age(hubAt) > 45 ? St.Bad : St.Wait, Age(hubAt) > 45 ? "Encendido, pero no contesta" : "Casi listo…"); return; }
    Set(hub, St.Ok, "En marcha");
    Piece(jarvis, "jarvis", Get(sv, "jarvis"), "En marcha"); Piece(tunnel, "tunnel", Get(sv, "tunnel"), "Conectado a internet"); Piece(vc, "visionclaude", Get(sv, "visionclaude"), "La app del iPhone ya conecta");
    var th = Get(Get(sv, "tunnel"), "health"); if (tunnel.S == St.Ok && vc.S == St.Ok && th != null && !Yes(Get(th, "ok"))) Set(tunnel, St.Wait, "Encendido, comprobando internet…");
    if (Yes(Get(Get(sv, "visionclaude"), "running")) && Yes(Get(Get(sv, "visionclaude"), "waiting"))) Set(vc, St.You, "Esperando tu Enter");
  }
  void Piece(Row r, string id, object s, string ok) {
    if (Yes(Get(s, "running"))) { Set(r, St.Ok, ok); return; }
    // the hub starts its pieces by itself a few seconds after booting; ask only if one stays off (e.g. you had stopped it by hand)
    bool own = Yes(Get(s, "autostart")) && !Yes(Get(s, "manualStop")); double wait = own ? 45 : 4;
    if (Age(hubAt) > wait && asked.Add(id)) { try { Hub("/api/service/" + id + "/start", "POST", "{}"); } catch { } }
    bool bad = Age(hubAt) > wait + 60; Set(r, bad ? St.Bad : St.Wait, bad ? "No arranca: míralo en ATRIO HUB" : "Arrancando…");
  }
  void After() {
    done = Array.TrueForAll(rows, r => r.S == St.Ok); Fit();
    if (NeedsYou && !reminded) { reminded = true; System.Media.SystemSounds.Exclamation.Play(); WindowState = FormWindowState.Normal; TopMost = true; Activate(); }
    if (!NeedsYou) { TopMost = false; reminded = false; } Invalidate();
  }
  static void Start(string f, string a) { try { Process.Start(new ProcessStartInfo(f, a) { UseShellExecute = true, WorkingDirectory = Path.Combine(Docs, "hub") }); } catch (Exception) { } }
  new void Click(string h) {
    if (h == "x") Close();
    else if (h == "hub") Start(Path.Combine(Docs, @"app\dist\ATRIO-win32-x64\ATRIO.exe"), "");
    else if (h == "here") { TopMost = false; ThreadPool.QueueUserWorkItem(delegate { try { Hub("/api/service/visionclaude/visible", "POST", "{\"show\":true}"); } catch { } }); }   // opens the window; Enter is yours
  }

  // ── looks ──
  static GraphicsPath Rr(RectangleF r, float d) { var p = new GraphicsPath(); p.AddArc(r.X, r.Y, d, d, 180, 90); p.AddArc(r.Right - d, r.Y, d, d, 270, 90); p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.X, r.Bottom - d, d, d, 90, 90); p.CloseFigure(); return p; }
  static void Glow(Graphics g, float x, float y, float r, Color c) { using (var p = new GraphicsPath()) { p.AddEllipse(x - r, y - r, 2 * r, 2 * r); using (var b = new PathGradientBrush(p)) { b.CenterColor = c; b.SurroundColors = new[] { Color.FromArgb(0, c) }; g.FillPath(b, p); } } }
  static void Glass(Graphics g, RectangleF r, float d, int a, Color edge) { using (var p = Rr(r, d)) using (var b = new SolidBrush(Color.FromArgb(a, 255, 255, 255))) using (var e = new Pen(edge, 1)) { g.FillPath(b, p); g.DrawPath(e, p); } }
  static readonly Color Ok = Color.FromArgb(48, 209, 88), Warn = Color.FromArgb(255, 214, 10), Bad = Color.FromArgb(255, 105, 97), Acc = Color.FromArgb(127, 184, 255);
  void Txt(Graphics g, string s, float px, FontStyle f, Color c, float x, float y, float w) { using (var ft = new Font(f == FontStyle.Bold ? "Segoe UI Semibold" : "Segoe UI", px, FontStyle.Regular, GraphicsUnit.Pixel)) using (var b = new SolidBrush(c)) using (var sf = new StringFormat { Trimming = StringTrimming.EllipsisCharacter }) g.DrawString(s, ft, b, new RectangleF(x, y, w, px * 6), sf); }
  void Btn(Graphics g, string id, string t, RectangleF r, bool main) {
    hot[id] = new RectangleF(r.X * k, r.Y * k, r.Width * k, r.Height * k); bool h = hover == id;
    using (var p = Rr(r, 28)) { if (main) using (var b = new LinearGradientBrush(r, h ? Color.FromArgb(190, 220, 255) : Color.FromArgb(169, 209, 255), Color.FromArgb(91, 155, 255), 90f)) g.FillPath(b, p); else using (var b = new SolidBrush(Color.FromArgb(h ? 60 : 34, 255, 255, 255))) g.FillPath(b, p); }
    using (var ft = new Font("Segoe UI Semibold", 14, FontStyle.Regular, GraphicsUnit.Pixel)) using (var b = new SolidBrush(main ? Color.FromArgb(6, 20, 48) : Color.White)) using (var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center }) g.DrawString(t, ft, b, r, sf);
  }
  protected override void OnPaint(PaintEventArgs e) {
    var g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias; g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit; g.ScaleTransform(k, k); hot.Clear(); float W = Width / k, H = Height / k;
    Glow(g, 60, -20, 330, Color.FromArgb(150, 40, 90, 220)); Glow(g, W, H * .75f, 320, Color.FromArgb(120, 92, 60, 220));
    Color dim = Color.FromArgb(178, 190, 220), hair = Color.FromArgb(30, 255, 255, 255), edge = Color.FromArgb(52, 255, 255, 255);
    int ok = 0; bool bad = false; foreach (var r in rows) { if (r.S == St.Ok) ok++; if (r.S == St.Bad) bad = true; }
    Txt(g, done ? "Todo listo" : NeedsYou ? "Falta tu Enter" : bad ? "Algo no arranca" : "Iniciando ATRIO", 28, FontStyle.Bold, Color.White, 24, 24, 340);
    Txt(g, done ? "Ya puedes abrir ATRIO en el iPhone" : ok + " de " + rows.Length + " en marcha", 14.5f, FontStyle.Regular, dim, 26, 64, 380);
    hot["x"] = new RectangleF((W - 50) * k, 18 * k, 32 * k, 32 * k); using (var b = new SolidBrush(Color.FromArgb(hover == "x" ? 60 : 28, 255, 255, 255))) g.FillEllipse(b, W - 50, 18, 32, 32); using (var p = new Pen(Color.White, 1.8f) { StartCap = LineCap.Round, EndCap = LineCap.Round }) { g.DrawLine(p, W - 39, 29, W - 29, 39); g.DrawLine(p, W - 29, 29, W - 39, 39); }
    float y = 102, rh = 56; Glass(g, new RectangleF(20, y, W - 40, rh * rows.Length + 8), 40, 20, edge); y += 4;
    for (int i = 0; i < rows.Length; i++, y += rh) { var r = rows[i]; if (i > 0) using (var p = new Pen(hair)) g.DrawLine(p, 76, y, W - 36, y);
      float cx = 48, cy = y + rh / 2; Color c = r.S == St.Ok ? Ok : r.S == St.You ? Warn : r.S == St.Bad ? Bad : Acc;
      if (r.S == St.Wait) { using (var p = new Pen(Color.FromArgb(40, 255, 255, 255), 2.6f)) g.DrawEllipse(p, cx - 10, cy - 10, 20, 20); using (var p = new Pen(Acc, 2.6f) { StartCap = LineCap.Round, EndCap = LineCap.Round }) g.DrawArc(p, cx - 10, cy - 10, 20, 20, spin, 100); }
      else { using (var b = new SolidBrush(c)) g.FillEllipse(b, cx - 12, cy - 12, 24, 24); using (var p = new Pen(Color.FromArgb(200, 0, 0, 0), 2.4f) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round }) if (r.S == St.Ok) g.DrawLines(p, new[] { new PointF(cx - 5, cy + .5f), new PointF(cx - 1.5f, cy + 4), new PointF(cx + 5, cy - 4) }); else { g.DrawLine(p, cx, cy - 6, cx, cy + 1); g.DrawLine(p, cx, cy + 5.5f, cx, cy + 5.6f); } }
      Txt(g, r.Name, 15.5f, FontStyle.Bold, Color.White, 74, y + 8, 300); Txt(g, r.Info, 13, FontStyle.Regular, r.S == St.You ? Warn : r.S == St.Bad ? Bad : dim, 74, y + 29, W - 110); }
    y += 18;
    if (NeedsYou) { Glass(g, new RectangleF(20, y, W - 40, 238), 40, 26, Color.FromArgb(120, Warn)); Txt(g, "Acéptalo tú, a mano", 17, FontStyle.Bold, Color.White, 40, y + 14, 350);
      string[] st = { "Abre Termius en el iPhone", "Toca «VisionClaude»", "Lee el aviso y pulsa Enter para aceptar" };
      for (int i = 0; i < 3; i++) { float yy = y + 46 + i * 30; using (var b = new SolidBrush(Color.FromArgb(44, Warn))) g.FillEllipse(b, 40, yy, 22, 22); using (var ft = new Font("Segoe UI Semibold", 12.5f, FontStyle.Regular, GraphicsUnit.Pixel)) using (var b = new SolidBrush(Warn)) using (var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center }) g.DrawString((i + 1).ToString(), ft, b, new RectangleF(40, yy, 22, 22), sf); Txt(g, st[i], 14.5f, FontStyle.Regular, Color.White, 72, yy + 1, 320); }
      Txt(g, "Hace falta cada vez que apagas el PC. Hasta entonces la app no conecta.", 12.5f, FontStyle.Regular, dim, 40, y + 138, W - 80);
      Btn(g, "here", "Abrir el aviso en este PC", new RectangleF(36, y + 186, W - 72, 38), false); }
    else if (done) { Btn(g, "hub", "Abrir ATRIO HUB", new RectangleF(20, y, W - 40, 44), true); Txt(g, "Puedes cerrar esta ventana: todo sigue en marcha.", 12.5f, FontStyle.Regular, dim, 24, y + 56, W - 48); }
    else Txt(g, "Puedes cerrar esta ventana: no se para nada.", 12.5f, FontStyle.Regular, dim, 24, y, W - 48);
  }
  void Shot(string which, string file) {   // draws a state to a picture, for checking the design; starts nothing
    demo = true; foreach (var r in rows) r.S = St.Ok; hub.Info = "En marcha"; if (which == "you") { vc.S = St.You; vc.Info = "Esperando tu Enter"; } if (which == "start") { jarvis.S = tunnel.S = vc.S = St.Wait; jarvis.Info = tunnel.Info = vc.Info = "Arrancando…"; } if (which == "bad") { cine.S = St.Bad; cine.Info = "Jellyfin no responde (arranca con Windows)"; }
    done = which == "done"; spin = 40; Fit(); using (var b = new Bitmap(Width, Height)) { using (var g = Graphics.FromImage(b)) { g.Clear(BackColor); OnPaint(new PaintEventArgs(g, new Rectangle(0, 0, Width, Height))); } b.Save(file); }
  }
  [STAThread] static int Main(string[] a) {
    SetProcessDPIAware(); Application.EnableVisualStyles();
    if (a.Length == 3 && a[0] == "--shot") { new Launcher().Shot(a[1], a[2]); return 0; }
    if (a.Length == 2 && a[0] == "--check") { var l = new Launcher(); l.hubLaunched = true; l.Look(); using (var w = new StreamWriter(a[1])) foreach (var r in l.rows) w.WriteLine(r.Name + " | " + r.S + " | " + r.Info); return 0; }   // looks once, starts nothing
    bool first; using (var m = new Mutex(true, "Local\\IniciarATRIO", out first)) { if (!first) { MessageBox.Show("«Iniciar ATRIO» ya está abierto.", "ATRIO"); return 0; } Application.Run(new Launcher { login = Array.IndexOf(a, "--login") >= 0 }); } return 0;
  }
}
