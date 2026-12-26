import SwiftUI

// MARK: - ATRIO theme

extension Color {
    static let origenBG = Color(red: 10/255, green: 4/255, blue: 3/255)
    static let origenAccent = Color(red: 1, green: 122/255, blue: 48/255)
    static let origenText = Color(red: 1, green: 230/255, blue: 216/255)
    static let origenDim = Color(red: 1, green: 230/255, blue: 216/255).opacity(0.55)
    static let origenOK = Color(red: 125/255, green: 1, blue: 154/255)
}

// MARK: - Data (same as the PC hub and the web app: hub/data/life.json)

struct LifeHabit: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var icon: String
    var target: Int
    var unit: String?
    var kind: String?
    var count: Int
    var done: Bool
    var streak: Int
    var best: Int
    var week: [Double]
    var isWater: Bool { kind == "water" }
}

struct LifeDay: Codable, Equatable { let day: String; let pct: Double }

struct Life: Codable, Equatable {
    var name: String?
    var today: String
    var habits: [LifeHabit]
    var xp: Int
    var level: Int
    var levelFrom: Int
    var levelTo: Int
    var days: [LifeDay]
    var doneToday: Int
}

private struct LifeEnvelope: Codable { let life: Life? }

// MARK: - Client: talks to the PC through the VisionClaude channel (same address + token as the glasses)

@MainActor
final class LifeStore: ObservableObject {
    @Published var life: Life?
    @Published var offline: String?
    @Published var xpBurst = 0          // bumps when a habit gets completed (+10 XP float)
    private var busy = 0                // skip polling while our own request is in flight

    private func request(_ path: String, body: [String: Any]? = nil) async throws -> Data {
        let config = ClaudeConfig.load()
        guard !config.channelToken.isEmpty else { throw HubError.msg("Pon el token del canal en Ajustes (pestaña Gafas → ⚙︎).") }
        var req = URLRequest(url: config.baseURL.appendingPathComponent(path), timeoutInterval: 15)
        req.setValue("Bearer \(config.channelToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { req.httpMethod = "POST"; req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { Unlink.trigger(); throw HubError.msg("Desvinculado desde el PC") }
        if code == 502 { throw HubError.msg("El hub del PC no responde. ¿Está encendido?") }
        if code == 404 { throw HubError.msg("Reinicia VisionClaude en el PC para activar Hoy.") }
        guard (200..<300).contains(code) else { throw HubError.msg("Error \(code)") }
        return data
    }

    func load() async {
        guard busy == 0 else { return }
        do {
            let l = try JSONDecoder().decode(Life.self, from: try await request("app/life"))
            if l != life { withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { life = l } }
            offline = nil
        } catch { if offline == nil { Haptics.error() }; offline = (error as? HubError)?.text ?? "Sin conexión con el PC" }
    }

    @discardableResult
    private func post(_ path: String, _ body: [String: Any], success: Bool = false) async -> Bool {
        busy += 1; defer { busy -= 1 }
        do {
            let data = try await request(path, body: body)
            if let env = try? JSONDecoder().decode(LifeEnvelope.self, from: data), let l = env.life { withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { life = l } }
            else if let l = try? JSONDecoder().decode(Life.self, from: data) { withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { life = l } }
            offline = nil
            if success { Haptics.success() }
            return true
        } catch { Haptics.error(); offline = (error as? HubError)?.text ?? "Sin conexión con el PC"; busy -= 1; await load(); busy += 1; return false }
    }

    /// Tap: one-shot habits toggle, counted habits add one.
    func tap(_ h: LifeHabit) async {
        let completes = !h.done && (h.target == 1 || h.count + 1 >= h.target)
        Haptics.select()
        if completes { xpBurst += 1 }
        optimistic(h.id) { $0.count = h.target > 1 ? $0.count + 1 : ($0.done ? 0 : 1); $0.done = $0.count >= $0.target }
        await post("app/life/step", h.target > 1 ? ["id": h.id, "delta": 1] : ["id": h.id, "set": h.done ? 0 : 1], success: completes || h.isWater)
    }
    func minus(_ h: LifeHabit) async {
        guard h.count > 0 else { return }
        Haptics.select()
        optimistic(h.id) { $0.count -= 1; $0.done = $0.count >= $0.target }
        await post("app/life/step", ["id": h.id, "delta": -1])
    }
    func save(id: String?, name: String, icon: String, target: Int, unit: String) async {
        var b: [String: Any] = ["name": name, "icon": icon, "target": target, "unit": unit]
        if let id { b["id"] = id }
        await post("app/life/habit", b, success: true)
    }
    func archive(_ id: String, _ on: Bool = true) async { await post("app/life/habit", ["id": id, "archived": on], success: true) }
    func setName(_ n: String) async { await post("app/life/name", ["name": n], success: true) }

    private func optimistic(_ id: String, _ f: (inout LifeHabit) -> Void) {
        guard var l = life, let i = l.habits.firstIndex(where: { $0.id == id }) else { return }
        f(&l.habits[i]); l.doneToday = l.habits.filter(\.done).count
        withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { life = l }
    }
}

enum HubError: Error { case msg(String); var text: String { if case .msg(let s) = self { return s }; return "" } }

// MARK: - Hoy tab

struct HoyView: View {
    @StateObject private var store = LifeStore()
    @Environment(\.scenePhase) private var phase
    @State private var editing: HabitDraft?
    @State private var askName = false
    @State private var nameDraft = ""
    @State private var burst = false

    private var habits: [LifeHabit] { store.life?.habits.filter { !$0.isWater } ?? [] }
    private var water: LifeHabit? { store.life?.habits.first(where: \.isWater) }

    var body: some View {
        ZStack {
            OrigenBackground()
            ScrollView {
                VStack(spacing: 14) {
                    header
                    if let msg = store.offline { OfflineBanner(msg: msg) }
                    if let w = water { WaterCard(h: w, onPlus: { Task { await store.tap(w) } }, onMinus: { Task { await store.minus(w) } }) }
                    habitGrid
                    if let l = store.life { WeekCard(days: l.days) }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .refreshable { await Haptics.refresh { await store.load(); return store.offline == nil } }
            if burst {
                Text("+10 XP").font(.system(size: 30, weight: .heavy, design: .rounded)).foregroundStyle(Color.origenAccent)
                    .shadow(color: .origenAccent.opacity(0.8), radius: 12)
                    .transition(.asymmetric(insertion: .scale(scale: 0.4).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)))
            }
        }
        .sensoryFeedback(.success, trigger: store.xpBurst)
        .onChange(of: store.xpBurst) {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) { burst = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { withAnimation(.easeOut(duration: 0.4)) { burst = false } }
        }
        .task {   // live sync with the PC hub while this tab is on screen
            while !Task.isCancelled {
                if phase == .active { await store.load() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .onChange(of: phase) { if phase == .active { Task { await store.load() } } }
        .onReceive(NotificationCenter.default.publisher(for: .origenPaired)) { _ in Task { await store.load() } }
        .sheet(item: $editing) { d in
            HabitForm(draft: d) { r in
                editing = nil
                Task {
                    switch r {
                    case .save(let x): await store.save(id: x.id, name: x.name, icon: x.icon, target: x.target, unit: x.unit)
                    case .archive(let id): await store.archive(id)
                    }
                }
            }
            .presentationDetents([.medium]).presentationBackground(.ultraThinMaterial)
        }
        .alert("¿Cómo te llamo?", isPresented: $askName) {
            TextField("Tu nombre", text: $nameDraft)
            Button("Guardar") { Task { await store.setName(nameDraft) } }
            Button("Cancelar", role: .cancel) {}
        }
    }

    // greeting + level ring
    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting).font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(Color.origenText)
                    .onTapGesture { nameDraft = store.life?.name ?? ""; askName = true }
                Text(subtitle).font(.subheadline).foregroundStyle(Color.origenDim)
            }
            Spacer()
            if let l = store.life {
                let span = max(1, l.levelTo - l.levelFrom), p = Double(l.xp - l.levelFrom) / Double(span)
                ZStack {
                    Circle().stroke(Color.origenAccent.opacity(0.15), lineWidth: 6)
                    Circle().trim(from: 0, to: max(0.02, p)).stroke(Color.origenAccent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90)).shadow(color: .origenAccent.opacity(0.6), radius: 6)
                    VStack(spacing: 0) {
                        Text("NV").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.origenDim)
                        Text("\(l.level)").font(.system(size: 22, weight: .bold, design: .rounded)).foregroundStyle(Color.origenText).contentTransition(.numericText())
                    }
                }
                .frame(width: 62, height: 62)
                .animation(.spring(response: 0.6, dampingFraction: 0.7), value: l.xp)
            }
        }
        .padding(.top, 8)
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: .now)
        let g = h < 6 ? "Buenas noches" : h < 14 ? "Buenos días" : h < 21 ? "Buenas tardes" : "Buenas noches"
        if let n = store.life?.name, !n.isEmpty { return "\(g), \(n)" }
        return g
    }
    private var subtitle: String {
        guard let l = store.life else { return "Conectando con el PC…" }
        let f = Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "es_ES")))
        return "\(f.prefix(1).uppercased() + f.dropFirst()) · \(l.doneToday)/\(l.habits.count) · \(l.xp) XP"
    }

    private var habitGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(habits) { h in
                HabitCard(h: h)
                    .onTapGesture { Task { await store.tap(h) } }
                    .contextMenu {
                        if h.target > 1 && h.count > 0 { Button { Task { await store.minus(h) } } label: { Label("Quitar uno", systemImage: "minus.circle") } }
                        Button { editing = HabitDraft(h) } label: { Label("Editar", systemImage: "pencil") }
                        Button(role: .destructive) { Task { await store.archive(h.id) } } label: { Label("Archivar", systemImage: "archivebox") }
                    }
            }
            Button { editing = HabitDraft(nil) } label: {
                VStack(spacing: 6) { Image(systemName: "plus").font(.title2); Text("Nuevo hábito").font(.footnote) }
                    .foregroundStyle(Color.origenDim).frame(maxWidth: .infinity, minHeight: 124)
                    .background(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.origenAccent.opacity(0.35), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])))
            }
            .buttonStyle(PressStyle())
        }
    }
}

// MARK: - Pieces

struct OrigenBackground: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1/20)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            ZStack {
                Color.origenBG
                RadialGradient(colors: [Color(red: 0.55, green: 0.17, blue: 0.05).opacity(0.55), .clear], center: UnitPoint(x: 0.5 + 0.3 * sin(t / 9), y: 0.05 + 0.08 * cos(t / 11)), startRadius: 10, endRadius: 420)
                RadialGradient(colors: [Color(red: 0.6, green: 0.08, blue: 0.04).opacity(0.35), .clear], center: UnitPoint(x: 0.5 - 0.35 * cos(t / 13), y: 0.95), startRadius: 10, endRadius: 380)
            }
            .ignoresSafeArea()
        }
    }
}

/// Cards and big buttons: springy press + light tap haptic.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.94 : 1).animation(.spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { if configuration.isPressed { Haptics.tap() } }
    }
}

/// Default for every other button in the app: looks like the system one (tinted, fades on press) and taps.
struct TapStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { TapBody(configuration: configuration) }
    private struct TapBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .foregroundStyle(configuration.role == .destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint))
                .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.55 : 1)
                .contentShape(Rectangle())
                .onChange(of: configuration.isPressed) { if configuration.isPressed { Haptics.tap() } }
        }
    }
}

struct HabitCard: View {
    let h: LifeHabit
    @State private var pressed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(h.icon).font(.system(size: 28))
                Spacer()
                ZStack {
                    Circle().strokeBorder(h.done ? Color.origenAccent : Color.origenDim.opacity(0.6), lineWidth: 1.6)
                    if h.done { Circle().fill(Color.origenAccent); Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(Color.origenBG).transition(.scale.combined(with: .opacity)) }
                }
                .frame(width: 26, height: 26)
            }
            Text(h.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.origenText).lineLimit(2).minimumScaleFactor(0.85)
            HStack(spacing: 6) {
                if h.target > 1 { Text("\(h.count)/\(h.target)").font(.caption.monospacedDigit()).foregroundStyle(Color.origenDim).contentTransition(.numericText()) }
                if h.streak > 0 { Text("🔥 \(h.streak)").font(.caption.weight(.semibold)).foregroundStyle(Color.origenAccent).contentTransition(.numericText()) }
                Spacer()
            }
            HStack(spacing: 4) {
                ForEach(Array(h.week.enumerated()), id: \.offset) { _, v in
                    Capsule().fill(v >= 1 ? Color.origenAccent : v > 0 ? Color.origenAccent.opacity(0.45) : Color.origenAccent.opacity(0.12)).frame(height: 5)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 124, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(LinearGradient(colors: h.done ? [Color(red: 0.55, green: 0.2, blue: 0.07).opacity(0.75), Color(red: 0.22, green: 0.07, blue: 0.03).opacity(0.85)]
                                                    : [Color(red: 0.16, green: 0.06, blue: 0.03).opacity(0.75), Color(red: 0.08, green: 0.03, blue: 0.02).opacity(0.8)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
        )
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(h.done ? Color.origenAccent.opacity(0.6) : Color.origenAccent.opacity(0.18), lineWidth: 1))
        .shadow(color: h.done ? Color.origenAccent.opacity(0.28) : .clear, radius: 14)
        .scaleEffect(pressed ? 0.94 : 1)
        .animation(.spring(response: 0.45, dampingFraction: 0.62), value: h.done)
        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: pressed)
        .onLongPressGesture(minimumDuration: 0.5, pressing: { pressed = $0 }, perform: {})
        .sensoryFeedback(.impact(weight: .light), trigger: h.count)
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

struct WaterCard: View {
    let h: LifeHabit
    let onPlus: () -> Void
    let onMinus: () -> Void

    var body: some View {
        let p = min(1, Double(h.count) / Double(max(1, h.target)))
        HStack(spacing: 16) {
            ZStack(alignment: .bottom) {
                GlassShape().fill(Color.origenAccent.opacity(0.08))
                Rectangle().fill(LinearGradient(colors: [Color(red: 1, green: 0.62, blue: 0.35), Color.origenAccent], startPoint: .top, endPoint: .bottom))
                    .frame(height: 74 * p).mask(GlassShape())
                    .frame(maxHeight: .infinity, alignment: .bottom)
                GlassShape().stroke(Color.origenAccent.opacity(0.7), lineWidth: 1.5)
            }
            .frame(width: 52, height: 74)
            .animation(.spring(response: 0.7, dampingFraction: 0.65), value: h.count)
            VStack(alignment: .leading, spacing: 6) {
                Text("Agua").font(.caption.weight(.bold)).tracking(2).foregroundStyle(Color.origenAccent)
                Text("\(h.count) / \(h.target) \(h.unit ?? "")").font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(Color.origenText).contentTransition(.numericText())
                HStack(spacing: 4) {
                    ForEach(0..<h.target, id: \.self) { i in
                        Image(systemName: i < h.count ? "drop.fill" : "drop").font(.system(size: 11)).foregroundStyle(i < h.count ? Color.origenAccent : Color.origenDim.opacity(0.5))
                    }
                }
            }
            Spacer()
            VStack(spacing: 10) {
                Button(action: onPlus) { Image(systemName: "plus").font(.headline).frame(width: 44, height: 44).background(Circle().fill(Color.origenAccent)).foregroundStyle(Color.origenBG) }
                Button(action: onMinus) { Image(systemName: "minus").font(.subheadline).frame(width: 34, height: 34).background(Circle().strokeBorder(Color.origenAccent.opacity(0.5))).foregroundStyle(Color.origenText) }
                    .disabled(h.count == 0).opacity(h.count == 0 ? 0.4 : 1)
            }
            .buttonStyle(PressStyle())
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.origenAccent.opacity(0.22)))
        .sensoryFeedback(.impact(weight: .light), trigger: h.count)
    }
}

struct GlassShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - r.width * 0.14, y: r.maxY - 6))
        p.addQuadCurve(to: CGPoint(x: r.maxX - r.width * 0.14 - 6, y: r.maxY), control: CGPoint(x: r.maxX - r.width * 0.14, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.14 + 6, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX + r.width * 0.14, y: r.maxY - 6), control: CGPoint(x: r.minX + r.width * 0.14, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

struct WeekCard: View {
    let days: [LifeDay]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Esta semana").font(.caption.weight(.bold)).tracking(2).foregroundStyle(Color.origenAccent)
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(days, id: \.day) { d in
                    VStack(spacing: 6) {
                        ZStack(alignment: .bottom) {
                            Capsule().fill(Color.origenAccent.opacity(0.1))
                            Capsule().fill(Color.origenAccent).frame(height: max(4, 70 * d.pct)).shadow(color: .origenAccent.opacity(d.pct > 0 ? 0.5 : 0), radius: 5)
                        }
                        .frame(height: 70)
                        Text(label(d.day)).font(.caption2).foregroundStyle(Color.origenDim)
                    }
                }
            }
            .animation(.spring(response: 0.6, dampingFraction: 0.75), value: days)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.origenAccent.opacity(0.22)))
    }
    private func label(_ s: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: s) else { return "" }
        let n = Calendar.current.component(.weekday, from: d)   // 1 = Sunday
        return ["D", "L", "M", "X", "J", "V", "S"][n - 1]
    }
}

// MARK: - New / edit habit

struct HabitDraft: Identifiable {
    var id: String?
    var name = ""
    var icon = "✦"
    var target = 1
    var unit = ""
    var formID = UUID()
    init(_ h: LifeHabit?) { if let h { id = h.id; name = h.name; icon = h.icon; target = h.target; unit = h.unit ?? "" } }
}

enum HabitFormResult { case save(HabitDraft), archive(String) }

struct HabitForm: View {
    @State var draft: HabitDraft
    let done: (HabitFormResult) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nombre (ej.: Estirar 10 minutos)", text: $draft.name)
                HStack { Text("Icono"); Spacer(); TextField("✦", text: $draft.icon).multilineTextAlignment(.trailing).frame(width: 60) }
                Stepper("Veces al día: \(draft.target)", value: $draft.target, in: 1...50)
                if draft.target > 1 { TextField("Unidad (vasos, páginas…)", text: $draft.unit) }
                if let id = draft.id {
                    Button("Archivar hábito", role: .destructive) { done(.archive(id)) }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle(draft.id == nil ? "Nuevo hábito" : "Editar hábito")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") { done(.save(draft)) }.disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .tint(.origenAccent)
    }
}

