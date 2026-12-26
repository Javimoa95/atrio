import SwiftUI
import Charts
import AVFoundation

// MARK: - Loose JSON (the hub's status is big and changes shape often; read it like the web app does)

enum JSON: Decodable, Equatable {
    case null, bool(Bool), num(Double), str(String), arr([JSON]), obj([String: JSON])
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .num(n) }
        else if let s = try? c.decode(String.self) { self = .str(s) }
        else if let a = try? c.decode([JSON].self) { self = .arr(a) }
        else { self = .obj(try c.decode([String: JSON].self)) }
    }
    subscript(_ k: String) -> JSON { if case .obj(let o) = self { return o[k] ?? .null }; return .null }
    subscript(_ i: Int) -> JSON { if case .arr(let a) = self, i >= 0, i < a.count { return a[i] }; return .null }
    var array: [JSON] { if case .arr(let a) = self { return a }; return [] }
    var keys: [String] { if case .obj(let o) = self { return Array(o.keys) }; return [] }
    var string: String? {
        switch self { case .str(let s): return s; case .num(let n): return n == n.rounded() ? String(Int(n)) : String(n); case .bool(let b): return b ? "sí" : "no"; default: return nil }
    }
    var double: Double? { if case .num(let n) = self { return n }; if case .str(let s) = self { return Double(s) }; return nil }
    var int: Int? { double.map { Int($0) } }
    var bool: Bool { switch self { case .bool(let b): return b; case .num(let n): return n != 0; case .str(let s): return !s.isEmpty; case .null: return false; default: return true } }
    var isNull: Bool { self == .null }
    /// Timestamps arrive as ms numbers or ISO strings.
    var date: Date? {
        if let n = double, n > 1e11 { return Date(timeIntervalSince1970: n / 1000) }
        if case .str(let s) = self { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.date(from: s) ?? ISO8601DateFormatter().date(from: s) }
        return nil
    }
}

// MARK: - Store for Sistemas / Sitios / Logs

@MainActor
final class HubStore: ObservableObject {
    @Published var status: JSON?
    @Published var sites: JSON?
    @Published var logText: [String: [(name: String, text: String)]] = [:]
    @Published var offline: String?
    @Published var busy: Set<String> = []
    @Published var toast: String?

    func request(_ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 30) async throws -> Data {
        let config = ClaudeConfig.load()
        guard !config.channelToken.isEmpty else { throw HubError.msg("Pon el token del canal en Ajustes (pestaña Gafas → ⚙︎).") }
        var req = URLRequest(url: config.baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        req.setValue("Bearer \(config.channelToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { req.httpMethod = "POST"; req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { Unlink.trigger(); throw HubError.msg("Desvinculado desde el PC") }
        if code == 502 { throw HubError.msg("El hub del PC no responde. ¿Está encendido?") }
        if code == 404 { throw HubError.msg("Reinicia VisionClaude en el PC para activar esta pestaña.") }
        guard (200..<300).contains(code) else { throw HubError.msg("Error \(code)") }
        return data
    }

    func loadStatus() async {
        do {
            let s = try JSONDecoder().decode(JSON.self, from: try await request("app/status"))
            if s != status { status = s }
            offline = nil
        } catch { if offline == nil { Haptics.error() }; offline = (error as? HubError)?.text ?? "Sin conexión con el PC" }
    }
    func loadSites() async {
        if let s = try? JSONDecoder().decode(JSON.self, from: try await request("app/sites")), s != sites { sites = s }
    }
    func loadLogs(_ id: String) async {
        guard let j = try? JSONDecoder().decode(JSON.self, from: try await request("app/logs/\(id)")) else { return }
        logText[id] = j["files"].array.map { f in
            let lines = (f["text"].string ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            return (f["name"].string ?? "log", lines.suffix(300).joined(separator: "\n"))
        }
    }

    func action(_ key: String, _ path: String, body: [String: Any] = [:], done msg: String? = nil, timeout: TimeInterval = 30) async {
        busy.insert(key); defer { busy.remove(key) }
        do {
            let data = try await request(path, body: body, timeout: timeout)
            if path == "app/jarvis/call", let j = try? JSONDecoder().decode(JSON.self, from: data) { show(j["reply"].string.flatMap { $0.isEmpty ? nil : $0 } ?? "Te está llamando.") }
            else if let msg { show(msg) }
            Haptics.success()
        } catch { Haptics.error(); show((error as? HubError)?.text ?? error.localizedDescription) }
        try? await Task.sleep(for: .seconds(2))
        await loadStatus()
    }

    func show(_ s: String) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { toast = s }
        let now = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if self.toast == now { withAnimation { self.toast = nil } } }
    }
}

// MARK: - Shared bits

struct Card<Content: View>: View {
    let title: String
    var trailing: AnyView? = nil
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title.uppercased()).font(.caption.weight(.bold)).tracking(2).foregroundStyle(Color.origenAccent)
                Spacer()
                trailing
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.origenAccent.opacity(0.22)))
    }
}

struct Dot: View {
    let state: String   // ok / warn / bad / ""
    var body: some View {
        Circle().fill(color).frame(width: 9, height: 9).shadow(color: color.opacity(0.8), radius: state.isEmpty ? 0 : 4)
    }
    var color: Color { state == "ok" ? .origenOK : state == "warn" ? .yellow : state == "bad" ? .red : Color.origenDim.opacity(0.5) }
}

struct KV: View {
    let k: String, v: String
    var state = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).font(.subheadline).foregroundStyle(Color.origenDim)
            Spacer(minLength: 12)
            Text(v).font(.system(.footnote, design: .monospaced)).multilineTextAlignment(.trailing)
                .foregroundStyle(state == "ok" ? Color.origenOK : state == "warn" ? .yellow : state == "bad" ? .red : Color.origenText)
        }
    }
}

struct Bar: View {
    let pct: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.origenAccent.opacity(0.12))
                Capsule().fill(pct >= 90 ? Color.red : pct >= 70 ? Color.yellow : Color.origenAccent).frame(width: g.size.width * min(1, max(0, pct / 100)))
            }
        }
        .frame(height: 6)
        .animation(.spring(response: 0.6, dampingFraction: 0.8), value: pct)
    }
}

struct ToastBanner: View {
    let text: String
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Color.origenText).padding(.horizontal, 16).padding(.vertical, 12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.origenAccent.opacity(0.4)))
            .padding(.horizontal, 20).padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

func ago(_ d: Date?) -> String {
    guard let d else { return "nunca" }
    let s = Int(Date().timeIntervalSince(d))
    return s < 60 ? "ahora" : s < 3600 ? "hace \(s / 60) min" : s < 86400 ? "hace \(s / 3600) h" : "hace \(s / 86400) d"
}
func until(_ d: Date?) -> String {
    guard let d else { return "—" }
    let m = max(0, Int(d.timeIntervalSinceNow / 60))
    return m >= 1440 ? "\(m / 1440) d \(m % 1440 / 60) h" : m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
}
func okWord(_ s: String?) -> Bool {
    guard let s = s?.lowercased() else { return false }
    return ["listo", "conectad", "activ", "vinculad", "ok"].contains { s.contains($0) } && !s.contains("sin ") && !s.hasPrefix("no ")
}

/// Polls while the tab is on screen and the app is active.
struct LivePoll: ViewModifier {
    let every: Double
    let work: () async -> Void
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content
            .task { while !Task.isCancelled { if phase == .active { await work() }; try? await Task.sleep(for: .seconds(every)) } }
            .onChange(of: phase) { if phase == .active { Task { await work() } } }
    }
}

struct OfflineBanner: View {
    let msg: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(msg, systemImage: "wifi.exclamationmark").font(.footnote).foregroundStyle(Color.origenText)
            if msg.contains("token") || msg.contains("Token") { PairButton() }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.red.opacity(0.18)))
    }
}

// MARK: - Sistemas

struct SistemasView: View {
    @EnvironmentObject var hub: HubStore
    @State private var confirm: (id: String, action: String)?   // start / stop / restart / all

    private let names: [String: (String, String)] = ["jarvis": ("JARVIS", "asistente · puerto 3000"), "visionclaude": ("VisionClaude", "Claude Code de las gafas"), "tunnel": ("Túnel", "origen.example.com")]

    var body: some View {
        ZStack(alignment: .bottom) {
            OrigenBackground()
            ScrollView {
                VStack(spacing: 14) {
                    PageHeader(title: "Sistemas", status: hub.status)
                    if let m = hub.offline { OfflineBanner(msg: m) }
                    if let s = hub.status {
                        services(s)
                        jarvis(s)
                        claude(s["claude"])
                        credits(s["credits"])
                        pc(s)
                    }
                    if true {
                        Card(title: "Vincular") {
                            Text("Para vincular este iPhone (o uno nuevo) con el PC: en ATRIO del PC pulsa «Vincular móvil» y escanea el QR.").font(.footnote).foregroundStyle(Color.origenDim)
                            PairButton()
                        }
                    } else if hub.offline == nil { ProgressView().tint(.origenAccent).padding(40) }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .refreshable { await Haptics.refresh { await hub.loadStatus(); return hub.offline == nil } }
            if let t = hub.toast { ToastBanner(text: t) }
        }
        .modifier(LivePoll(every: 10) { await hub.loadStatus() })
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
            if let c = confirm {
                Button(verb(c.action).0, role: c.action == "stop" ? .destructive : nil) { run(c) }
                Button("Cancelar", role: .cancel) {}
            }
        } message: {
            if let c = confirm { Text(c.action == "all" ? "Arranca JARVIS, VisionClaude y el túnel si están apagados." : c.action == "stop" ? "Se quedará apagado hasta que lo inicies otra vez." : "Se manda la orden al PC.") }
        }
    }

    private func verb(_ a: String) -> (String, String) {
        switch a { case "stop": return ("Detener", "Detenido"); case "restart": return ("Reiniciar", "Reiniciando…"); case "all": return ("Iniciar todo", "Arrancando todo…"); default: return ("Iniciar", "Arrancando…") }
    }
    private var confirmTitle: String {
        guard let c = confirm else { return "" }
        return c.action == "all" ? "¿Iniciar todos los servicios?" : "¿\(verb(c.action).0) \(names[c.id]?.0 ?? c.id)?"
    }
    private func ask(_ id: String, _ action: String) { Haptics.warning(); confirm = (id, action) }
    private func run(_ c: (id: String, action: String)) {
        let path = c.action == "all" ? "app/start-all" : "app/service/\(c.id)/\(c.action)"
        Task { await hub.action(c.id, path, done: verb(c.action).1) }
    }

    // services
    @ViewBuilder private func services(_ s: JSON) -> some View {
        Card(title: "Servicios", trailing: AnyView(
            Button { ask("all", "all") } label: {
                Text("Iniciar todo").font(.caption.weight(.bold)).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().strokeBorder(Color.origenOK.opacity(0.6))).foregroundStyle(Color.origenOK)
            }.buttonStyle(PressStyle()).disabled(hub.busy.contains("all"))
        )) {
            ForEach(["jarvis", "visionclaude", "tunnel"], id: \.self) { id in serviceRow(id, s["services"][id], vc: s["vc"]) }
        }
    }

    @ViewBuilder private func serviceRow(_ id: String, _ x: JSON, vc: JSON) -> some View {
        let busy = hub.busy.contains(id)
        let running = x["running"].bool
        let state = busy || x["waiting"].bool ? "warn" : running ? "ok" : x["manualStop"].bool ? "" : "bad"
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Dot(state: state)
                VStack(alignment: .leading, spacing: 2) {
                    Text(names[id]!.0).font(.headline).foregroundStyle(Color.origenText)
                    Text(busy ? "trabajando…" : running ? "\(x["detail"].string ?? names[id]!.1)\(x["pid"].int.map { " · pid \($0)" } ?? "")" : x["manualStop"].bool ? "detenido por ti" : "apagado")
                        .font(.caption.monospaced()).foregroundStyle(Color.origenDim)
                }
                Spacer()
                Toggle("auto", isOn: Binding(get: { x["autostart"].bool }, set: { v in Haptics.select(); Task { await hub.action(id + "-auto", "app/service/\(id)/autostart", body: ["value": v]) } }))
                    .labelsHidden().tint(.origenAccent).scaleEffect(0.8)
                Text("auto").font(.caption2).foregroundStyle(Color.origenDim)
            }
            if id == "visionclaude" && running {
                let n = vc["appClients"].int ?? 0
                KV(k: "App iPhone", v: n > 0 ? "\(n) conectada\(n > 1 ? "s" : "")" : "sin conectar", state: n > 0 ? "ok" : "warn")
                KV(k: "Gafas · última foto", v: ago(vc["lastGlassesFrameAt"].date))
                KV(k: "Voz ElevenLabs", v: vc["tts"].bool ? "activa" : "sin clave", state: vc["tts"].bool ? "ok" : "warn")
            }
            if id == "tunnel", !x["health"].isNull {
                let h = x["health"]
                KV(k: "origen.example.com", v: h["ok"].bool ? "\(h["ms"].int ?? 0) ms" : (h["error"].string ?? "HTTP \(h["status"].string ?? "?")"), state: h["ok"].bool ? "ok" : "bad")
            }
            if id == "visionclaude" {
                Text(x["waiting"].bool ? "Esperando que pulses Enter en su ventana del PC." : "Se controla desde el PC: esta app habla a través de él.")
                    .font(.caption).foregroundStyle(x["waiting"].bool ? Color.yellow : Color.origenDim)
            } else {
                HStack(spacing: 8) {
                    Spacer()
                    if busy { ProgressView().tint(.origenAccent) }
                    else if running {
                        if id == "jarvis" { svcButton("Detener", .red) { ask(id, "stop") } }
                        svcButton("↻ Reiniciar", .origenText) { ask(id, "restart") }
                    } else {
                        svcButton("Iniciar", .origenOK) { ask(id, "start") }
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.25)))
    }

    private func svcButton(_ t: String, _ c: Color, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Text(t).font(.caption.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 8)
                .background(Capsule().strokeBorder(c.opacity(0.55))).foregroundStyle(c)
        }.buttonStyle(PressStyle())
    }

    // JARVIS
    @ViewBuilder private func jarvis(_ s: JSON) -> some View {
        let j = s["jarvis"]
        Card(title: "JARVIS", trailing: AnyView(Text(j.isNull ? "apagado" : "\(j["ms"].int ?? 0) ms").font(.caption.monospaced()).foregroundStyle(Color.origenDim))) {
            let calling = hub.busy.contains("call")
            Button { Task { await hub.action("call", "app/jarvis/call", timeout: 120) } } label: {
                Label(calling ? "Llamando…" : "Llámame", systemImage: "phone.fill").font(.headline).tracking(2)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.origenOK.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.origenOK.opacity(calling ? 0.9 : 0.5)))
                    .foregroundStyle(Color.origenOK)
                    .shadow(color: calling ? Color.origenOK.opacity(0.5) : .clear, radius: 12)
            }
            .buttonStyle(PressStyle()).disabled(j.isNull || calling)
            .sensoryFeedback(.impact(weight: .medium), trigger: calling)
            if j.isNull { Text("JARVIS está apagado.").foregroundStyle(Color.origenDim) }
            else {
                let cal = j["calendar"]
                KV(k: "Modelo", v: j["model"].string ?? "—")
                KV(k: "Teléfono", v: j["phone"].string ?? "—", state: okWord(j["phone"].string) ? "ok" : "warn")
                KV(k: "Calendario", v: "iCloud \(cal["icloud"].string ?? "—") · Google \(cal["google"].string ?? "—")", state: okWord(cal["icloud"].string) || okWord(cal["google"].string) ? "ok" : "warn")
                KV(k: "WhatsApp", v: j["whatsapp"].string ?? "—", state: okWord(j["whatsapp"].string) ? "ok" : "warn")
                KV(k: "Acceso remoto", v: j["remote"]["state"].string ?? "—", state: okWord(j["remote"]["state"].string) ? "ok" : "warn")
                KV(k: "Recordatorios pendientes", v: j["reminders"].string ?? "0")
                KV(k: "Tareas de código en curso", v: j["tasks"].string ?? "0", state: (j["tasks"].int ?? 0) > 0 ? "warn" : "")
                KV(k: "Memorias · notas", v: "\(j["memories"].string ?? "0") · \(j["notes"].string ?? "0")")
            }
        }
    }

    // Claude usage
    @ViewBuilder private func claude(_ c: JSON) -> some View {
        Card(title: "Uso de Claude", trailing: AnyView(
            Button { Task { await hub.action("cu", "app/claude-usage/refresh", timeout: 110) } } label: {
                if hub.busy.contains("cu") { ProgressView().tint(.origenAccent) }
                else { HStack(spacing: 4) { Text(c["at"].date.map { ago($0) } ?? "").font(.caption2); Image(systemName: "arrow.clockwise") }.foregroundStyle(Color.origenDim) }
            }
        )) {
            usage("Límite 5 h", c["fiveHour"]["pct"].double, c["fiveHour"]["resetsAt"].date.map { "se reinicia en " + until($0) } ?? "—")
            usage("Semanal", c["sevenDay"]["pct"].double, c["sevenDay"]["resetsAt"].date.map { "en " + until($0) } ?? "—")
            usage("Contexto Claude Code", c["ctx"]["cc"]["pct"].double, ctx(c["ctx"]["cc"]))
            usage("Contexto gafas", c["ctx"]["vc"]["pct"].double, ctx(c["ctx"]["vc"]))
        }
    }
    private func ctx(_ x: JSON) -> String {
        guard let t = x["tokens"].double else { return "sin datos" }
        let w = x["window"].double ?? 1_000_000
        return "\(Int(t / 1000))k de \(w >= 1_000_000 ? "\(Int(w / 1_000_000))M" : "\(Int(w / 1000))k")"
    }
    private func usage(_ label: String, _ pct: Double?, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack { Text(label).font(.subheadline).foregroundStyle(Color.origenText); Spacer(); Text(pct.map { "\(Int($0))%" } ?? "—").font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle((pct ?? 0) >= 90 ? .red : (pct ?? 0) >= 70 ? .yellow : Color.origenAccent) }
            Bar(pct: pct ?? 0)
            Text(sub).font(.caption2).foregroundStyle(Color.origenDim)
        }
    }

    // credits
    @ViewBuilder private func credits(_ list: JSON) -> some View {
        Card(title: "Créditos", trailing: AnyView(
            Button { Task { await hub.action("cr", "app/credits/refresh", done: "Actualizando créditos…") } } label: { Image(systemName: "arrow.clockwise").foregroundStyle(Color.origenDim) }
        )) {
            ForEach(Array(list.array.enumerated()), id: \.offset) { _, x in
                let kind = x["kind"].string ?? ""
                if !x["error"].isNull {
                    creditRow(x["name"].string ?? "", sub: x["error"].string ?? "", value: "error", state: "bad")
                } else if kind == "money" {
                    creditRow(x["name"].string ?? "", sub: "saldo de prepago", value: String(format: "%.2f %@", x["balance"].double ?? 0, x["currency"].string ?? ""), state: "ok")
                } else if kind == "link" {
                    if let u = URL(string: x["link"].string ?? "") { Link(destination: u) { creditRow(x["name"].string ?? "", sub: "ver en su web", value: "↗", state: "") } }
                } else {
                    let pct = (x["limit"].double ?? 0) > 0 ? (x["used"].double ?? 0) / (x["limit"].double ?? 1) * 100 : 0
                    VStack(spacing: 6) {
                        creditRow(x["name"].string ?? "", sub: x["resets"].date.map { "se renueva en " + until($0) } ?? "", value: "\((x["left"].int ?? 0).formatted()) quedan", state: pct >= 90 ? "bad" : pct >= 70 ? "warn" : "ok")
                        Bar(pct: pct)
                    }
                }
            }
        }
    }
    private func creditRow(_ name: String, sub: String, value: String, state: String) -> some View {
        HStack(spacing: 10) {
            Dot(state: state)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.subheadline).foregroundStyle(Color.origenText)
                if !sub.isEmpty { Text(sub).font(.caption2).foregroundStyle(Color.origenDim).lineLimit(2) }
            }
            Spacer()
            Text(value).font(.footnote.monospaced()).foregroundStyle(Color.origenText)
        }
    }

    // PC + weather
    @ViewBuilder private func pc(_ s: JSON) -> some View {
        let p = s["pc"]
        let mem = (p["memTotal"].double ?? 0) > 0 ? (1 - (p["memFree"].double ?? 0) / (p["memTotal"].double ?? 1)) * 100 : 0
        let disk = (p["disk"]["total"].double ?? 0) > 0 ? (1 - (p["disk"]["free"].double ?? 0) / (p["disk"]["total"].double ?? 1)) * 100 : 0
        let up = p["uptime"].double ?? 0
        Card(title: "PC · \(p["host"].string ?? "")", trailing: AnyView(Text(up > 0 ? "encendido \(Int(up) / 86400)d \(Int(up) % 86400 / 3600)h" : "").font(.caption2).foregroundStyle(Color.origenDim))) {
            HStack { Spacer(); Ring(pct: p["cpu"].double ?? 0, label: "CPU"); Spacer(); Ring(pct: mem, label: "RAM"); Spacer(); Ring(pct: disk, label: "Disco"); Spacer() }
            forecast(s["weather"])
        }
    }
    @ViewBuilder private func forecast(_ w: JSON) -> some View {
        let d = w["daily"]
        if d["time"].array.count >= 4 {
            HStack(spacing: 8) {
                ForEach(1..<4, id: \.self) { i in
                    VStack(spacing: 4) {
                        Text(weekday(d["time"][i].string)).font(.caption2).foregroundStyle(Color.origenDim)
                        Image(systemName: wmo(d["weather_code"][i].int ?? 0)).symbolRenderingMode(.multicolor).font(.title3)
                        Text("\(d["temperature_2m_max"][i].int ?? 0)° / \(d["temperature_2m_min"][i].int ?? 0)°").font(.caption.monospacedDigit()).foregroundStyle(Color.origenText)
                        Text("\(d["precipitation_probability_max"][i].int ?? 0)% lluvia").font(.caption2).foregroundStyle(Color.origenDim)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.25)))
                }
            }
        }
    }
    private func weekday(_ s: String?) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let s, let d = f.date(from: s) else { return "" }
        return d.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "es_ES")))
    }
}

func wmo(_ c: Int) -> String {
    c == 0 ? "sun.max.fill" : c <= 2 ? "cloud.sun.fill" : c == 3 ? "cloud.fill" : c <= 48 ? "cloud.fog.fill" : c <= 67 || (80...82).contains(c) ? "cloud.rain.fill" : c <= 77 ? "cloud.snow.fill" : "cloud.bolt.rain.fill"
}

struct Ring: View {
    let pct: Double, label: String
    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.origenAccent.opacity(0.14), lineWidth: 6)
                Circle().trim(from: 0, to: min(1, max(0.01, pct / 100))).stroke(pct >= 90 ? Color.red : Color.origenAccent, style: StrokeStyle(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90))
                Text("\(Int(pct))%").font(.system(size: 14, weight: .semibold, design: .monospaced)).foregroundStyle(Color.origenText).contentTransition(.numericText())
            }
            .frame(width: 64, height: 64)
            .animation(.spring(response: 0.7, dampingFraction: 0.8), value: pct)
            Text(label).font(.caption).foregroundStyle(Color.origenDim)
        }
    }
}

/// Title + PC online pill + weather, shared by the tabs.
struct PageHeader: View {
    let title: String
    let status: JSON?
    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 28, weight: .semibold, design: .rounded)).foregroundStyle(Color.origenText)
                HStack(spacing: 6) {
                    Dot(state: status == nil ? "bad" : "ok")
                    Text(status == nil ? "PC sin conexión" : "\(status?["pc"]["host"].string ?? "PC") · en línea").font(.caption).foregroundStyle(Color.origenDim)
                }
            }
            Spacer()
            if let w = status?["weather"], !w["current"].isNull {
                HStack(spacing: 6) {
                    Image(systemName: wmo(w["current"]["weather_code"].int ?? 0)).symbolRenderingMode(.multicolor)
                    Text("\(w["name"].string ?? "") · \(w["current"]["temperature_2m"].int ?? 0)°").font(.subheadline).foregroundStyle(Color.origenText)
                }
            }
        }
        .padding(.top, 8)
    }
}

// MARK: - Sitios

struct SitiosView: View {
    @EnvironmentObject var hub: HubStore
    @State private var selected: String?
    @State private var checking = false

    var body: some View {
        ZStack(alignment: .bottom) {
            OrigenBackground()
            ScrollView {
                VStack(spacing: 14) {
                    PageHeader(title: "Sitios", status: hub.status)
                    if let m = hub.offline { OfflineBanner(msg: m) }
                    Card(title: "Webs", trailing: AnyView(
                        Button { Task { checking = true; _ = try? await hub.request("app/sites/check", body: [:], timeout: 60); await hub.loadSites(); checking = false } } label: {
                            if checking { ProgressView().tint(.origenAccent) } else { Text("Comprobar").font(.caption.weight(.bold)).foregroundStyle(Color.origenAccent) }
                        }
                    )) {
                        ForEach(Array((hub.sites?["sites"].array ?? []).enumerated()), id: \.offset) { _, s in
                            Button { selected = s["name"].string } label: { SiteRow(site: s) }.buttonStyle(PressStyle())
                        }
                        if hub.sites == nil { ProgressView().tint(.origenAccent).frame(maxWidth: .infinity) }
                    }
                    links
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .refreshable { await Haptics.refresh { await hub.loadSites(); return hub.sites != nil } }
        }
        .modifier(LivePoll(every: 20) { await hub.loadSites() })
        .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let s = hub.sites?["sites"].array.first(where: { $0["name"].string == selected }) {
                SiteDetail(site: s).presentationDetents([.large]).presentationBackground(Color.origenBG)
            }
        }
    }

    @ViewBuilder private var links: some View {
        let ls = hub.sites?["links"].array ?? []
        if !ls.isEmpty {
            let groups = Dictionary(grouping: ls, by: { $0["group"].string ?? "Otros" })
            ForEach(groups.keys.sorted(), id: \.self) { g in
                Card(title: g) {
                    ForEach(Array(groups[g]!.enumerated()), id: \.offset) { _, l in
                        if let u = URL(string: l["url"].string ?? "") {
                            Link(destination: u) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(l["name"].string ?? "").font(.subheadline).foregroundStyle(Color.origenText)
                                        Text(l["note"].string ?? u.host() ?? "").font(.caption2).foregroundStyle(Color.origenDim)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right").foregroundStyle(Color.origenAccent)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct SiteRow: View {
    let site: JSON
    var body: some View {
        let ch = site["checks"].array, l = ch.last ?? .null
        let st = ch.isEmpty ? "" : !l["ok"].bool ? "bad" : (l["status"].int ?? 200) >= 300 ? "warn" : "ok"
        let day = ch.filter { ($0["ts"].date ?? .distantPast) > Date().addingTimeInterval(-86400) }
        HStack(spacing: 10) {
            Dot(state: st)
            VStack(alignment: .leading, spacing: 2) {
                Text(site["name"].string ?? "").font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText)
                Text(day.isEmpty ? "" : String(format: "%.1f%% 24 h", 100 * Double(day.filter { $0["ok"].bool }.count) / Double(day.count))).font(.caption2).foregroundStyle(Color.origenDim)
            }
            Spacer()
            let pts = ch.suffix(40).filter { $0["ok"].bool }.compactMap { $0["ms"].double }
            if pts.count > 1 {
                Chart(Array(pts.enumerated()), id: \.offset) { i, v in LineMark(x: .value("i", i), y: .value("ms", v)).foregroundStyle(st == "bad" ? Color.red : Color.origenAccent).interpolationMethod(.monotone) }
                    .chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 80, height: 24)
            }
            Text(ch.isEmpty ? "—" : l["ok"].bool ? "\(l["ms"].int ?? 0) ms" : "CAÍDO").font(.footnote.monospaced()).foregroundStyle(st == "bad" ? .red : Color.origenText).frame(width: 64, alignment: .trailing)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

struct SiteDetail: View {
    let site: JSON
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ch = site["checks"].array, l = ch.last ?? .null
        let day = ch.filter { ($0["ts"].date ?? .distantPast) > Date().addingTimeInterval(-86400) }
        let okd = day.filter { $0["ok"].bool }
        let up = day.isEmpty ? "—" : String(format: "%.1f%%", 100 * Double(okd.count) / Double(day.count))
        let avg = okd.isEmpty ? "—" : "\(Int(okd.compactMap { $0["ms"].double }.reduce(0, +) / Double(okd.count))) ms"
        let tls = site["tlsExpires"].date.map { Int($0.timeIntervalSinceNow / 86400) }
        let rec = Array(ch.suffix(60))
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("\(site["url"].string ?? "")\(site["title"].string.map { " · «\($0)»" } ?? "")").font(.caption).foregroundStyle(Color.origenDim)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        kpi("Estado", ch.isEmpty ? "—" : l["ok"].bool ? (l["status"].string ?? "") : "CAÍDO", ch.isEmpty ? Color.origenDim : l["ok"].bool ? ((l["status"].int ?? 200) >= 300 ? .yellow : .origenOK) : .red)
                        kpi("Disponible 24 h", up, .origenText)
                        kpi("Respuesta media", avg, .origenText)
                        kpi("Certificado SSL", tls.map { "\($0) días" } ?? "—", tls == nil ? Color.origenDim : tls! < 14 ? .red : tls! < 30 ? .yellow : .origenText)
                    }
                    section("Respuesta · últimas \(rec.count) comprobaciones")
                    Chart(Array(rec.enumerated()), id: \.offset) { i, c in
                        BarMark(x: .value("i", i), y: .value("ms", c["ok"].bool ? (c["ms"].double ?? 0) : (rec.compactMap { $0["ms"].double }.max() ?? 100)))
                            .foregroundStyle(c["ok"].bool ? ((c["status"].int ?? 200) >= 300 ? Color.yellow : Color.origenAccent) : Color.red.opacity(0.6))
                    }
                    .chartXAxis(.hidden).chartYAxis { AxisMarks(position: .leading) { _ in AxisValueLabel().foregroundStyle(Color.origenDim) } }
                    .frame(height: 140)
                    if let e = l["error"].string { section("Último error"); Text(e).font(.caption.monospaced()).foregroundStyle(.red) }
                    if let loc = l["location"].string { section("Redirección"); Text("\(l["status"].string ?? "") → \(loc)").font(.caption.monospaced()).foregroundStyle(Color.origenText) }
                    section("Caídas recientes")
                    let downs = ch.filter { !$0["ok"].bool }.suffix(10).reversed()
                    if downs.isEmpty { Text("Ninguna en lo guardado").font(.caption).foregroundStyle(Color.origenOK) }
                    ForEach(Array(downs.enumerated()), id: \.offset) { _, c in logLine(c) }
                    section("Registro")
                    ForEach(Array(ch.suffix(30).reversed().enumerated()), id: \.offset) { _, c in logLine(c) }
                    if let iss = site["tlsIssuer"].string { section("SSL"); Text("\(iss) · caduca \(site["tlsExpires"].date?.formatted(date: .abbreviated, time: .omitted) ?? "")").font(.caption.monospaced()).foregroundStyle(Color.origenText) }
                    if let u = URL(string: site["url"].string ?? "") {
                        Link(destination: u) { Label("Abrir web", systemImage: "safari").frame(maxWidth: .infinity, minHeight: 46).background(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.origenAccent.opacity(0.5))) }
                            .foregroundStyle(Color.origenAccent).padding(.top, 8)
                    }
                }
                .padding(16)
            }
            .background(OrigenBackground())
            .navigationTitle(site["name"].string ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
        }
        .tint(.origenAccent)
    }

    private func kpi(_ l: String, _ v: String, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(l.uppercased()).font(.caption2.weight(.semibold)).tracking(1).foregroundStyle(Color.origenDim)
            Text(v).font(.system(size: 20, weight: .semibold, design: .monospaced)).foregroundStyle(c).minimumScaleFactor(0.6).lineLimit(1)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.origenAccent.opacity(0.2)))
    }
    private func section(_ t: String) -> some View { Text(t.uppercased()).font(.caption.weight(.bold)).tracking(1.5).foregroundStyle(Color.origenAccent).padding(.top, 4) }
    private func logLine(_ c: JSON) -> some View {
        HStack(spacing: 10) {
            Text(c["ts"].date?.formatted(.dateTime.day().month(.abbreviated).hour().minute().second()) ?? "").frame(width: 120, alignment: .leading)
            Text(c["ok"].bool ? (c["status"].string ?? "") : "ERROR").foregroundStyle(c["ok"].bool ? ((c["status"].int ?? 200) >= 300 ? Color.yellow : Color.origenOK) : .red).frame(width: 46, alignment: .leading)
            Text("\(c["ms"].int ?? 0) ms").frame(width: 60, alignment: .leading)
            Text(c["error"].string ?? c["location"].string.map { "→ " + $0 } ?? "").foregroundStyle(Color.origenDim).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.caption2.monospaced()).foregroundStyle(Color.origenText)
    }
}

// MARK: - Logs

struct LogsView: View {
    @EnvironmentObject var hub: HubStore
    @AppStorage("logsSel") private var sel = "act"
    private let tabs = [("act", "Actividad"), ("jarvis", "JARVIS"), ("tunnel", "Túnel"), ("hub", "Hub")]

    var body: some View {
        ZStack {
            OrigenBackground()
            VStack(spacing: 12) {
                PageHeader(title: "Logs", status: hub.status).padding(.horizontal, 16)
                Picker("", selection: $sel) { ForEach(tabs, id: \.0) { Text($0.1).tag($0.0) } }
                    .pickerStyle(.segmented).padding(.horizontal, 16)
                if sel == "act" { activity } else { logs }
            }
        }
        .modifier(LivePoll(every: 10) { if sel == "act" { await hub.loadStatus() } else { await hub.loadLogs(sel) } })
        .onChange(of: sel) { if sel != "act" { Task { await hub.loadLogs(sel) } } }
        .sensoryFeedback(.selection, trigger: sel)
    }

    private var activity: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                let ev = hub.status?["events"].array ?? []
                if ev.isEmpty { Text("Sin actividad").foregroundStyle(Color.origenDim).padding(30) }
                ForEach(Array(ev.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .top, spacing: 10) {
                        Text(e["ts"].date?.formatted(date: .omitted, time: .shortened) ?? "").font(.caption.monospaced()).foregroundStyle(Color.origenDim).frame(width: 46, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text((e["source"].string ?? "").uppercased()).font(.caption2.weight(.bold)).foregroundStyle(Color.origenAccent)
                            Text(e["text"].string ?? "").font(.footnote).foregroundStyle(e["level"].string == "bad" ? .red : Color.origenText)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.25)))
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
    }

    private var logs: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    let files = hub.logText[sel] ?? []
                    if files.isEmpty { ProgressView().tint(.origenAccent).frame(maxWidth: .infinity).padding(30) }
                    ForEach(Array(files.enumerated()), id: \.offset) { _, f in
                        Text(f.name).font(.caption.weight(.bold)).foregroundStyle(Color.origenAccent)
                        Text(f.text.isEmpty ? "(vacío)" : f.text).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color.origenText.opacity(0.85))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.35)))
                .padding(.horizontal, 16).padding(.bottom, 20)
            }
            .onChange(of: hub.logText[sel]?.map(\.text).joined().count ?? 0) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }
}

// MARK: - Root: the 4 ATRIO hubs (Rutas lives in Ocio, Gafas in Sistemas)

struct HubCard: Identifiable {
    let id: String, name: String, sub: String, icon: String, tint: Color, tint2: Color
    static let all: [HubCard] = [
        .init(id: "sistemas", name: "Sistemas", sub: "PC, red, webs y gafas", icon: "cpu", tint: Color(red: 1, green: 0.48, blue: 0.19), tint2: Color(red: 1, green: 0.74, blue: 0.35)),
        .init(id: "trabajo", name: "Trabajo", sub: "Correo, calendario y tienda", icon: "briefcase.fill", tint: Color(red: 0.31, green: 0.55, blue: 1), tint2: Color(red: 0.5, green: 0.72, blue: 1)),
        .init(id: "banca", name: "Banca", sub: "Cuentas, gastos y pedidos", icon: "creditcard.fill", tint: Color(red: 0.08, green: 0.62, blue: 0.5), tint2: Color(red: 0.43, green: 0.94, blue: 0.75)),
        .init(id: "ocio", name: "Ocio", sub: "Pelis, pádel, música y rutas", icon: "sparkles.tv.fill", tint: Color(red: 0.92, green: 0.25, blue: 0.55), tint2: Color(red: 1, green: 0.6, blue: 0.3)),
    ]
}

struct RootView: View {
    @StateObject private var hub = HubStore()
    @State private var reinstall: JSON?
    @State private var reinstallHidden = false
    @State private var shown = false
    @State private var drift = false

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        return h < 6 ? "Buenas noches" : h < 13 ? "Buenos días" : h < 21 ? "Buenas tardes" : "Buenas noches"
    }
    private var dateText: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "es_ES"); f.dateFormat = "EEEE, d 'de' MMMM"
        return f.string(from: Date()).uppercased()
    }

    var body: some View {
        ZStack {
            // wallpaper: the 4 hub colours drifting behind frosted glass
            Color(red: 0.024, green: 0.027, blue: 0.05).ignoresSafeArea()
            GeometryReader { g in
                ZStack {
                    ForEach(Array(HubCard.all.enumerated()), id: \.offset) { i, c in
                        Circle().fill(c.tint.opacity(0.55)).frame(width: g.size.width * 0.9)
                            .blur(radius: 90)
                            .offset(x: (i % 2 == 0 ? -1 : 1) * g.size.width * (drift ? 0.30 : 0.22),
                                    y: (i < 2 ? -1 : 1) * g.size.height * (drift ? 0.20 : 0.27))
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
            }
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 9).repeatForever(autoreverses: true), value: drift)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(dateText).font(.system(size: 12, weight: .semibold)).tracking(1.2).foregroundStyle(.white.opacity(0.55))
                    Text(greeting).font(.system(size: 34, weight: .bold)).foregroundStyle(.white).padding(.top, 2)
                    Text("ATRIO").font(.system(size: 13, weight: .heavy)).tracking(3).foregroundStyle(.white.opacity(0.35)).padding(.top, 2)

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                        ForEach(Array(HubCard.all.enumerated()), id: \.element.id) { i, c in
                            Button { Haptics.tap(); HubRouter.shared.route = .init(hub: c.id, page: nil) } label: { card(c) }
                                .buttonStyle(HubPress())
                                .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 26).scaleEffect(shown ? 1 : 0.94)
                                .animation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.06 * Double(i)), value: shown)
                        }
                    }
                    .padding(.top, 26)

                    HStack(spacing: 8) {
                        Circle().fill(hub.status == nil ? Color.orange : Color.green).frame(width: 7, height: 7)
                        Text(hub.status == nil ? "Conectando con tu PC…" : "Conectado con tu PC").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                    }
                    .frame(maxWidth: .infinity).padding(.top, 28)
                }
                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 40)
            }
        }
        .environmentObject(hub)
        .overlay(alignment: .top) { RecordingPill().padding(.top, 2) }
        .overlay(alignment: .top) {
            if let r = reinstall, (r["due"].bool || r["expired"].bool), !reinstallHidden { ReinstallBanner(info: r, hidden: $reinstallHidden).padding(.top, 4) }
        }
        .modifier(LivePoll(every: 120) {
            if let r = try? await hubGET(hub, "app/reinstall") { withAnimation(.spring) { reinstall = r } }
        })
        .task { await hub.loadStatus() }
        .onAppear { shown = true; drift = true }
        .onReceive(NotificationCenter.default.publisher(for: .origenPaired)) { _ in
            Haptics.success()
            hub.show("✓ App vinculada con tu PC")
            Task { await hub.loadStatus(); await hub.loadSites() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .origenPairFailed)) { n in Haptics.error(); hub.show(n.object as? String ?? "No se pudo vincular") }
        .overlay(alignment: .bottom) { if let t = hub.toast { ToastBanner(text: t).padding(.bottom, 30) } }
        .preferredColorScheme(.dark)
    }

    private func card(_ c: HubCard) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Circle().fill(LinearGradient(colors: [c.tint2, c.tint], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .shadow(color: c.tint.opacity(0.7), radius: 14, y: 4)
                Image(systemName: c.icon).font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
            }
            .frame(width: 50, height: 50)
            Spacer(minLength: 18)
            Text(c.name).font(.system(size: 21, weight: .bold)).foregroundStyle(.white)
            Text(c.sub).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(2).fixedSize(horizontal: false, vertical: true).padding(.top, 3)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 186, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(LinearGradient(colors: [c.tint.opacity(0.32), c.tint.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
        }
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

/// iOS-like press: the card sinks a little and springs back.
struct HubPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.95 : 1).brightness(configuration.isPressed ? 0.06 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

// MARK: - Link with the PC by QR (the PC's "Vincular móvil" QR: https://<jarvis>/pair?c=<one-time code>)


enum Pairing {
    /// Swaps a one-time code for the VisionClaude address + token and saves them. Returns an error text or nil.
    static func redeem(code: String, jarvisHost: String) async -> String? {
        guard let url = URL(string: "https://\(jarvisHost)/api/pair/app") else { return "QR no válido" }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
        let device = await MainActor.run { Pairing.deviceName() }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["c": code, "device": device])
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let j = try JSONDecoder().decode(JSON.self, from: data)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, let host = j["host"].string, let token = j["token"].string else {
                return j["error"].string ?? "No se pudo vincular"
            }
            var c = ClaudeConfig.load()
            c.gatewayHost = host
            c.channelToken = token
            c.save()
            NotificationCenter.default.post(name: .origenPaired, object: nil)
            return nil
        } catch { return "Sin conexión con el PC: \(error.localizedDescription)" }
    }

    /// Name the PC shows in its list of linked phones. iOS 16+ returns a generic "iPhone" without a special entitlement,
    /// so add the model id to tell phones apart.
    @MainActor static func deviceName() -> String {
        let n = UIDevice.current.name
        var u = utsname(); uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (n.isEmpty || n == UIDevice.current.model) ? "iPhone de ATRIO (\(model))" : n
    }

    /// Accepts the PC's QR link or the origen:// link.
    static func parse(_ s: String) -> (code: String, host: String)? {
        guard let u = URLComponents(string: s) else { return nil }
        let c = u.queryItems?.first(where: { $0.name == "c" })?.value
        if u.scheme == "origen", let c, let h = u.queryItems?.first(where: { $0.name == "h" })?.value { return (c, h) }
        if u.scheme == "https", u.path == "/pair", let c, let h = u.host { return (c, h) }
        return nil
    }
}

extension Notification.Name { static let origenPaired = Notification.Name("origenPaired"); static let origenPairFailed = Notification.Name("origenPairFailed"); static let origenUnlinked = Notification.Name("origenUnlinked") }

struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerVC { let v = ScannerVC(); v.found = found; return v }
    func updateUIViewController(_ vc: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var found: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var done = false
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) else { return }
            session.addInput(input)
            let out = AVCaptureMetadataOutput()
            guard session.canAddOutput(out) else { return }
            session.addOutput(out)
            out.setMetadataObjectsDelegate(self, queue: .main)
            out.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
        }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); view.layer.sublayers?.first?.frame = view.bounds }
        override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); session.stopRunning() }
        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objs: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !done, let s = (objs.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
            done = true
            session.stopRunning()
            found?(s)
        }
    }
}

/// Full-screen "Vincular con QR" sheet.
struct PairSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var state: String? = nil   // nil = scanning; "busy"; "ok"; or an error text
    @State private var scanKey = UUID()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if state == nil || state == "busy" {
                QRScanner { s in handle(s) }.id(scanKey).ignoresSafeArea()
                RoundedRectangle(cornerRadius: 28).strokeBorder(Color.origenAccent, lineWidth: 3).frame(width: 250, height: 250)
                    .shadow(color: .origenAccent.opacity(0.7), radius: 12)
            }
            VStack {
                HStack { Spacer(); Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white.opacity(0.8)) } }.padding()
                Spacer()
                Group {
                    switch state {
                    case nil: Text("En el PC: ATRIO → Vincular móvil.\nApunta al código QR.")
                    case "busy": HStack(spacing: 10) { ProgressView().tint(.origenAccent); Text("Vinculando…") }
                    case "ok": VStack(spacing: 12) { Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Color.origenOK); Text("App vinculada con tu PC") }
                    default: VStack(spacing: 12) { Text(state ?? ""); Button("Escanear otra vez") { state = nil; scanKey = UUID() }.foregroundStyle(Color.origenAccent) }
                    }
                }
                .multilineTextAlignment(.center).font(.headline).foregroundStyle(Color.origenText)
                .padding(18).frame(maxWidth: .infinity)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20)).padding()
            }
        }
        .sensoryFeedback(.success, trigger: state == "ok")
    }

    private func handle(_ s: String) {
        guard let p = Pairing.parse(s) else { state = "Este QR no es el de ATRIO."; return }
        state = "busy"
        Task {
            if let err = await Pairing.redeem(code: p.code, jarvisHost: p.host) { state = err }
            else { state = "ok"; try? await Task.sleep(for: .seconds(1.2)); dismiss() }
        }
    }
}

/// Small "Vincular con QR" button shown where it is useful.
struct PairButton: View {
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            Label("Vincular con QR", systemImage: "qrcode.viewfinder").font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Capsule().strokeBorder(Color.origenAccent.opacity(0.6))).foregroundStyle(Color.origenAccent)
        }
        .buttonStyle(PressStyle())
        .fullScreenCover(isPresented: $open) { PairSheet() }
    }
}

// MARK: - Unlinked from the PC → lock the app
// Any 401 from the channel (HTTP or the glasses WebSocket) means the PC removed this phone's token.
// Clear the address + token, wipe caches, and show only the pairing screen.

enum Unlink {
    /// Safe from any thread. Does nothing if the app is already unlinked (late replies from in-flight requests).
    static func trigger() { Task { @MainActor in now() } }

    @MainActor static func now() {
        var c = ClaudeConfig.load()
        guard !c.channelToken.isEmpty || !c.gatewayHost.isEmpty else { return }
        c.channelToken = ""
        c.gatewayHost = ""
        c.save()
        URLCache.shared.removeAllCachedResponses()
        let fm = FileManager.default
        for dir in [fm.urls(for: .cachesDirectory, in: .userDomainMask).first, fm.temporaryDirectory].compactMap({ $0 }) {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: f) }
        }
        UserDefaults.standard.removeObject(forKey: "rootTab")
        NotificationCenter.default.post(name: .origenUnlinked, object: nil)
    }
}

/// App root: the tabs only exist while the phone is linked. Unlinking tears RootView down,
/// which stops every poll and drops every in-memory store (HubStore, LifeStore, the glasses session).
struct LinkGate: View {
    @State private var linked = !ClaudeConfig.load().channelToken.isEmpty
    @ObservedObject private var hubs = HubRouter.shared
    @State private var notice: (text: String, ok: Bool)?

    var body: some View {
        ZStack {
            if linked { RootView().transition(.opacity) }
            else { UnlinkedView(notice: notice).transition(.opacity.combined(with: .scale(scale: 1.04))) }
        }
        .animation(.easeInOut(duration: 0.4), value: linked)
        .fullScreenCover(item: Binding(get: { linked ? hubs.route : nil }, set: { hubs.route = $0 })) { r in HubScreen(route: r) }
        .onReceive(NotificationCenter.default.publisher(for: .origenUnlinked)) { _ in
            Haptics.error()
            notice = ("Desvinculado desde el PC", false)
            linked = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .origenPaired)) { _ in
            guard !linked else { return }
            Haptics.success()
            notice = ("✓ App vinculada con tu PC", true)
            Task { try? await Task.sleep(for: .seconds(1.3)); linked = !ClaudeConfig.load().channelToken.isEmpty; if linked { notice = nil } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .origenPairFailed)) { n in
            guard !linked else { return }
            Haptics.error()
            notice = (n.object as? String ?? "No se pudo vincular", false)
        }
    }
}

/// The only screen while unlinked: scan the PC's QR, paste its link, or type address + token.
struct UnlinkedView: View {
    let notice: (text: String, ok: Bool)?
    @State private var scan = false
    @State private var link = ""
    @State private var host = ""
    @State private var token = ""
    @State private var manual = false
    @State private var busy = false
    @State private var err: String?
    @State private var pulse = false

    var body: some View {
        ZStack {
            OrigenBackground()
            ScrollView {
                VStack(spacing: 22) {
                    Spacer(minLength: 50)
                    ZStack {
                        Circle().fill(Color.origenAccent.opacity(0.10)).frame(width: 150, height: 150).scaleEffect(pulse ? 1.12 : 0.9)
                        Circle().strokeBorder(Color.origenAccent.opacity(0.35), lineWidth: 2).frame(width: 118, height: 118).scaleEffect(pulse ? 0.96 : 1.06)
                        Image(systemName: "qrcode.viewfinder").font(.system(size: 50, weight: .semibold)).foregroundStyle(Color.origenAccent)
                            .symbolEffect(.pulse, options: .repeating)
                    }
                    .onAppear { withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { pulse = true } }

                    VStack(spacing: 8) {
                        Text("ATRIO").font(.system(size: 13, weight: .heavy)).tracking(4).foregroundStyle(Color.origenAccent)
                        Text("Escanea el QR de Vincular móvil en el PC").font(.system(size: 24, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.origenText).multilineTextAlignment(.center)
                        Text("En el PC: ATRIO → Vincular móvil.").font(.footnote).foregroundStyle(Color.origenDim)
                    }

                    if let n = notice {
                        Label(n.text, systemImage: n.ok ? "checkmark.circle.fill" : "link.badge.plus")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(n.ok ? Color.origenOK : Color.origenText)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(Capsule().fill((n.ok ? Color.origenOK : Color.red).opacity(0.16)))
                            .transition(.scale.combined(with: .opacity))
                    }

                    Button { scan = true } label: {
                        Label("Vincular con QR", systemImage: "qrcode.viewfinder").font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Capsule().fill(Color.origenAccent).shadow(color: Color.origenAccent.opacity(0.55), radius: 14))
                            .foregroundStyle(.black)
                    }
                    .buttonStyle(PressStyle())

                    VStack(alignment: .leading, spacing: 10) {
                        Text("¿Sin cámara? Pega el enlace de vinculación").font(.caption.weight(.semibold)).foregroundStyle(Color.origenDim)
                        HStack(spacing: 8) {
                            field("https://…/pair?c=…", text: $link)
                            Button { Task { await redeemLink() } } label: {
                                Image(systemName: busy ? "hourglass" : "arrow.right").font(.headline.weight(.bold)).foregroundStyle(.black)
                                    .frame(width: 44, height: 44).background(Circle().fill(link.isEmpty ? Color.white.opacity(0.1) : Color.origenAccent))
                            }
                            .disabled(link.isEmpty || busy).buttonStyle(PressStyle())
                        }
                        DisclosureGroup(isExpanded: $manual.animation(.spring(response: 0.4))) {
                            VStack(spacing: 8) {
                                field("Dirección (https://…)", text: $host)
                                SecureField("", text: $token, prompt: Text("Token del canal").foregroundColor(Color.origenDim))
                                    .textInputAutocapitalization(.never).autocorrectionDisabled().foregroundStyle(Color.origenText)
                                    .padding(12).background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
                                Button("Guardar y entrar") { saveManual() }
                                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 40)
                                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || token.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                            .padding(.top, 8)
                        } label: {
                            Text("Introducir dirección y token a mano").font(.caption.weight(.semibold)).foregroundStyle(Color.origenDim)
                        }
                        .tint(Color.origenAccent)
                        if let err { Text(err).font(.footnote).foregroundStyle(.red).transition(.opacity) }
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 20).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(0.85)))
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.origenAccent.opacity(0.18)))
                }
                .padding(.horizontal, 22).padding(.bottom, 30)
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: notice?.text)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .fullScreenCover(isPresented: $scan) { PairSheet() }
    }

    private func field(_ p: String, text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(p).foregroundColor(Color.origenDim))
            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).foregroundStyle(Color.origenText)
            .padding(12).background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
    }

    private func redeemLink() async {
        guard let p = Pairing.parse(link.trimmingCharacters(in: .whitespacesAndNewlines)) else { withAnimation { err = "Ese enlace no es el de Vincular móvil." }; Haptics.error(); return }
        busy = true; defer { busy = false }
        if let e = await Pairing.redeem(code: p.code, jarvisHost: p.host) { withAnimation { err = e }; Haptics.error() } else { err = nil }
    }

    private func saveManual() {
        var c = ClaudeConfig.load()
        c.gatewayHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        c.channelToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        c.save()
        err = nil
        NotificationCenter.default.post(name: .origenPaired, object: nil)
    }
}
