import SwiftUI
import Charts

// MARK: - Correo · Calendario · Stripe (read-only pages fed by the PC hub through the channel /app/* proxy)

/// GET app/<path>?query → JSON
@MainActor
func hubGET(_ hub: HubStore, _ path: String, _ q: [String: String] = [:], timeout: TimeInterval = 30) async throws -> JSON {
    var p = path
    if !q.isEmpty {
        var c = URLComponents()
        c.queryItems = q.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        p += "?" + (c.percentEncodedQuery ?? "")
    }
    let config = ClaudeConfig.load()
    guard !config.channelToken.isEmpty else { throw HubError.msg("Vincula la app con tu PC (Sistemas → Vincular).") }
    guard let url = URL(string: config.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + p) else { throw HubError.msg("Dirección mal formada") }
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.setValue("Bearer \(config.channelToken)", forHTTPHeaderField: "Authorization")
    let (data, resp) = try await URLSession.shared.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    if code == 401 { Unlink.trigger(); throw HubError.msg("Desvinculado desde el PC") }
    if code == 502 { throw HubError.msg("El hub del PC no responde. ¿Está encendido?") }
    if code == 404 { throw HubError.msg("Reinicia VisionClaude en el PC para activar esta pestaña.") }
    guard (200..<300).contains(code) else { throw HubError.msg("Error \(code)") }
    _ = hub
    return try JSONDecoder().decode(JSON.self, from: data)
}

extension JSON {
    /// Epoch milliseconds (number) or ISO text.
    var ms: Date? {
        if case .num(let n) = self { return Date(timeIntervalSince1970: n / 1000) }
        return date
    }
}

/// Fades + slides list rows in one after another.
struct Stagger: ViewModifier {
    let i: Int
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .offset(y: on ? 0 : 14)
            .scaleEffect(on ? 1 : 0.98)
            .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.85).delay(Double(min(i, 14)) * 0.035)) { on = true } }
    }
}
extension View { func stagger(_ i: Int) -> some View { modifier(Stagger(i: i)) } }

/// Horizontal pill switcher with a sliding highlight.
struct Pills: View {
    let items: [(id: String, label: String, badge: Int?)]
    @Binding var sel: String
    @Namespace private var ns
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(items, id: \.id) { it in
                        Button {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { sel = it.id; proxy.scrollTo(it.id, anchor: .center) }
                        } label: {
                            HStack(spacing: 5) {
                                Text(it.label).font(.subheadline.weight(sel == it.id ? .semibold : .regular))
                                if let b = it.badge, b > 0 {
                                    Text("\(b)").font(.caption2.weight(.bold).monospacedDigit())
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(Capsule().fill(sel == it.id ? Color.black.opacity(0.25) : Color.origenAccent.opacity(0.25)))
                                        .contentTransition(.numericText())
                                }
                            }
                            .foregroundStyle(sel == it.id ? Color.black : Color.origenText)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background {
                                if sel == it.id { Capsule().fill(Color.origenAccent).matchedGeometryEffect(id: "pill", in: ns).shadow(color: Color.origenAccent.opacity(0.5), radius: 8) }
                                else { Capsule().fill(Color.white.opacity(0.06)) }
                            }
                        }
                        .buttonStyle(PressStyle())
                        .id(it.id)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 2)
            }
        }
        .sensoryFeedback(.selection, trigger: sel)
    }
}

/// "This connection is off" card.
struct OffCard: View {
    let icon: String, title: String, text: String
    @State private var pulse = false
    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.origenAccent.opacity(0.12)).frame(width: 84, height: 84).scaleEffect(pulse ? 1.12 : 0.92)
                Image(systemName: icon).font(.system(size: 34, weight: .semibold)).foregroundStyle(Color.origenAccent)
            }
            Text(title).font(.headline).foregroundStyle(Color.origenText)
            Text(text).font(.footnote).foregroundStyle(Color.origenDim).multilineTextAlignment(.center)
        }
        .padding(24).frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.origenAccent.opacity(0.22)))
        .onAppear { withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { pulse = true } }
        .transition(.scale(scale: 0.95).combined(with: .opacity))
    }
}

struct Shimmer: View {
    @State private var x: CGFloat = -1
    var body: some View {
        VStack(spacing: 10) {
            ForEach(0..<5, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)).frame(height: 62)
                    .overlay(GeometryReader { g in
                        LinearGradient(colors: [.clear, Color.origenAccent.opacity(0.12), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.5).offset(x: x * g.size.width)
                    }.clipShape(RoundedRectangle(cornerRadius: 14)))
            }
        }
        .onAppear { withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { x = 1.5 } }
    }
}

func initials(_ s: String) -> String {
    let w = s.split(separator: " ").prefix(2).compactMap { $0.first }
    return w.isEmpty ? "?" : String(w).uppercased()
}
func shortWhen(_ d: Date?) -> String {
    guard let d else { return "" }
    if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
    if Calendar.current.isDateInYesterday(d) { return "ayer" }
    if d.timeIntervalSinceNow > -6 * 86400 { return d.formatted(.dateTime.weekday(.abbreviated)) }
    return d.formatted(.dateTime.day().month(.abbreviated))
}

// MARK: - Correo

struct CorreoView: View {
    @EnvironmentObject var hub: HubStore
    @AppStorage("mailFilter") private var filter = "inbox"
    @State private var msgs: [JSON] = []
    @State private var next = ""
    @State private var off: String?
    @State private var err: String?
    @State private var counts: JSON = .null
    @State private var q = ""
    @State private var loading = false
    @State private var open: JSON?
    @State private var gen = 0

    private let filters = [("inbox", "Entrada"), ("unread", "No leídos"), ("starred", "Destacados"), ("important", "Importantes"), ("sent", "Enviados"), ("all", "Todo")]

    var body: some View {
        ZStack {
            OrigenBackground()
            ScrollView {
                VStack(spacing: 14) {
                    PageHeader(title: "Correo", status: hub.status).padding(.horizontal, 16)
                    if let e = err { OfflineBanner(msg: e).padding(.horizontal, 16) }
                    if let o = off {
                        OffCard(icon: "envelope.badge.shield.half.filled", title: "Gmail sin permiso", text: "\(o)\nEn el PC: ATRIO → Conexiones → Google → Reconectar.").padding(.horizontal, 16)
                    } else {
                        Pills(items: filters.map { f in (f.0, f.1, f.0 == "inbox" ? counts["inbox"]["unread"].int : nil) }, sel: $filter)
                        search.padding(.horizontal, 16)
                        list.padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 24)
            }
            .refreshable { await Haptics.refresh { await load(reset: true); return err == nil } }
        }
        .modifier(LivePoll(every: 60) { await load(reset: msgs.isEmpty, quiet: !msgs.isEmpty) })
        .onChange(of: filter) { msgs = []; Task { await load(reset: true) } }
        .sheet(item: Binding(get: { open.map { MailRef(j: $0) } }, set: { open = $0?.j })) { r in
            MailDetail(summary: r.j).presentationBackground(Color.origenBG).presentationDragIndicator(.visible)
        }
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.origenDim)
            TextField("", text: $q, prompt: Text("Buscar en Gmail (from:, has:attachment…)").foregroundColor(Color.origenDim))
                .foregroundStyle(Color.origenText).textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search).onSubmit { msgs = []; Task { await load(reset: true) } }
            if !q.isEmpty {
                Button { q = ""; msgs = []; Task { await load(reset: true) } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.origenDim) }
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.origenAccent.opacity(0.18)))
        .animation(.spring(response: 0.3), value: q.isEmpty)
    }

    @ViewBuilder private var list: some View {
        if msgs.isEmpty && loading { Shimmer() }
        else if msgs.isEmpty && err == nil {
            VStack(spacing: 8) {
                Image(systemName: "tray").font(.system(size: 36)).foregroundStyle(Color.origenAccent.opacity(0.6))
                Text(q.isEmpty ? "Nada por aquí" : "Sin resultados").foregroundStyle(Color.origenDim)
            }.padding(40).transition(.opacity)
        }
        LazyVStack(spacing: 8) {
            ForEach(Array(msgs.enumerated()), id: \.element.idKey) { i, m in
                Button { open = m } label: { MailRow(m: m) }.buttonStyle(PressStyle()).stagger(i)
            }
            if !next.isEmpty {
                Button { Task { await load(reset: false) } } label: {
                    HStack { if loading { ProgressView().tint(.origenAccent) } else { Text("Cargar más").font(.subheadline.weight(.semibold)) } }
                        .frame(maxWidth: .infinity, minHeight: 44).foregroundStyle(Color.origenAccent)
                        .background(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.origenAccent.opacity(0.4)))
                }
                .buttonStyle(PressStyle())
                .onAppear { if !loading { Task { await load(reset: false) } } }
            }
        }
    }

    private func load(reset: Bool, quiet: Bool = false) async {
        if loading && !quiet { return }
        if !quiet { loading = true }
        gen += 1; let my = gen
        defer { if my == gen { loading = false } }
        var params = ["filter": filter, "max": "25"]
        if !q.isEmpty { params["q"] = q }
        if !reset && !quiet && !next.isEmpty { params["page"] = next }
        do {
            async let c = try? hubGET(hub, "app/mail/counts")
            let j = try await hubGET(hub, "app/mail", params)
            guard my == gen || quiet else { return }
            err = nil
            if let o = j["off"].string { withAnimation { off = o; msgs = [] }; return }
            off = nil
            let got = j["messages"].array
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                if reset || quiet { if got != Array(msgs.prefix(got.count)) || msgs.isEmpty { msgs = got; next = j["next"].string ?? "" } }
                else { msgs += got.filter { g in !msgs.contains { $0.idKey == g.idKey } }; next = j["next"].string ?? "" }
            }
            if let cc = await c { withAnimation { counts = cc } }
        } catch { err = (error as? HubError)?.text ?? "Sin conexión con el PC" }
    }
}

struct MailRef: Identifiable { let j: JSON; var id: String { j.idKey } }
extension JSON { var idKey: String { self["id"].string ?? UUID().uuidString } }

struct MailRow: View {
    let m: JSON
    var body: some View {
        let unread = m["unread"].bool
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(LinearGradient(colors: [Color.origenAccent.opacity(unread ? 0.9 : 0.35), Color.origenAccent.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(initials(m["from"].string ?? m["email"].string ?? "?")).font(.caption.weight(.bold)).foregroundStyle(unread ? Color.black : Color.origenText)
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(m["from"].string ?? m["email"].string ?? "").font(.subheadline.weight(unread ? .bold : .regular)).foregroundStyle(Color.origenText).lineLimit(1)
                    Spacer(minLength: 4)
                    if m["attach"].bool { Image(systemName: "paperclip").font(.caption2).foregroundStyle(Color.origenDim) }
                    if m["starred"].bool { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                    Text(shortWhen(m["at"].ms)).font(.caption2.monospacedDigit()).foregroundStyle(unread ? Color.origenAccent : Color.origenDim)
                }
                Text(m["subject"].string ?? "(sin asunto)").font(.footnote.weight(unread ? .semibold : .regular)).foregroundStyle(Color.origenText.opacity(0.92)).lineLimit(1)
                Text(m["snippet"].string ?? "").font(.caption).foregroundStyle(Color.origenDim).lineLimit(2)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(unread ? 0.95 : 0.7)))
        .overlay(alignment: .leading) { if unread { Capsule().fill(Color.origenAccent).frame(width: 3).padding(.vertical, 14).shadow(color: Color.origenAccent, radius: 4) } }
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.origenAccent.opacity(unread ? 0.3 : 0.12)))
        .contentShape(Rectangle())
    }
}

struct MailDetail: View {
    let summary: JSON
    @EnvironmentObject var hub: HubStore
    @Environment(\.dismiss) private var dismiss
    @State private var full: JSON?
    @State private var err: String?
    var body: some View {
        let m = full ?? summary
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(m["subject"].string ?? "(sin asunto)").font(.title3.weight(.semibold)).foregroundStyle(Color.origenText)
                    HStack(spacing: 10) {
                        ZStack { Circle().fill(Color.origenAccent.opacity(0.3)); Text(initials(m["from"].string ?? "?")).font(.caption.weight(.bold)).foregroundStyle(Color.origenText) }.frame(width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m["from"].string ?? "").font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText)
                            Text(m["email"].string ?? "").font(.caption).foregroundStyle(Color.origenDim)
                        }
                        Spacer()
                        Text(m["at"].ms?.formatted(date: .abbreviated, time: .shortened) ?? "").font(.caption2).foregroundStyle(Color.origenDim)
                    }
                    if !m["files"].array.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack { ForEach(Array(m["files"].array.enumerated()), id: \.offset) { _, f in
                                Label("\(f["name"].string ?? "") · \(ByteCountFormatter.string(fromByteCount: Int64(f["size"].int ?? 0), countStyle: .file))", systemImage: "doc")
                                    .font(.caption).foregroundStyle(Color.origenText).padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(Capsule().fill(Color.white.opacity(0.07)))
                            } }
                        }
                    }
                    Divider().overlay(Color.origenAccent.opacity(0.3))
                    if let e = err { Text(e).font(.footnote).foregroundStyle(.red) }
                    if full == nil && err == nil { Shimmer() }
                    else { Text(m["text"].string ?? m["snippet"].string ?? "").font(.callout).foregroundStyle(Color.origenText).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).transition(.opacity) }
                    if let u = URL(string: m["link"].string ?? "") {
                        Link(destination: u) { Label("Abrir en Gmail para responder", systemImage: "arrowshape.turn.up.left").frame(maxWidth: .infinity, minHeight: 46).background(RoundedRectangle(cornerRadius: 14).fill(Color.origenAccent.opacity(0.15))) }
                            .foregroundStyle(Color.origenAccent)
                    }
                }
                .padding(16)
                .animation(.easeOut(duration: 0.3), value: full == nil)
            }
            .background(OrigenBackground())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
        }
        .tint(.origenAccent)
        .task {
            do { let j = try await hubGET(hub, "app/mail/msg", ["id": summary.idKey]); if let o = j["off"].string { err = o } else { full = j } }
            catch { err = (error as? HubError)?.text ?? "No se pudo abrir" }
        }
    }
}

// MARK: - Calendario

struct CalendarioView: View {
    @EnvironmentObject var hub: HubStore
    @State private var week = 0                  // weeks from this one
    @State private var day = Calendar.current.startOfDay(for: Date())
    @State private var events: [JSON] = []
    @State private var off: String?
    @State private var err: String?
    @State private var loaded = false
    @State private var dir: Edge = .trailing

    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.locale = Locale(identifier: "es_ES"); return c }
    private var weekStart: Date { let t = cal.startOfDay(for: Date()); let s = cal.dateInterval(of: .weekOfYear, for: t)?.start ?? t; return cal.date(byAdding: .day, value: week * 7, to: s)! }
    private var days: [Date] { (0..<7).map { cal.date(byAdding: .day, value: $0, to: weekStart)! } }

    var body: some View {
        ZStack {
            OrigenBackground()
            ScrollView {
                VStack(spacing: 14) {
                    PageHeader(title: "Calendario", status: hub.status)
                    if let e = err { OfflineBanner(msg: e) }
                    if let o = off { OffCard(icon: "calendar.badge.exclamationmark", title: "Calendario sin conectar", text: o) }
                    nextUp
                    strip
                    dayList
                    Button { if let u = URL(string: "calshow:\(day.timeIntervalSinceReferenceDate)") { UIApplication.shared.open(u) } } label: {
                        Label("Crear o mover eventos en Calendario", systemImage: "calendar.badge.plus").font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44).foregroundStyle(Color.origenAccent)
                            .background(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.origenAccent.opacity(0.35)))
                    }.buttonStyle(PressStyle())
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .refreshable { await Haptics.refresh { await load(); return err == nil } }
        }
        .modifier(LivePoll(every: 120) { await load() })
        .onChange(of: week) { Task { await load() } }
        .sensoryFeedback(.selection, trigger: day)
    }

    private func on(_ d: Date) -> [JSON] {
        let s = cal.startOfDay(for: d), e = cal.date(byAdding: .day, value: 1, to: s)!
        return events.filter { ev in
            guard let a = ev["start"].ms else { return false }
            let b = max(ev["end"].ms ?? a, a)
            return a < e && (b > s || a >= s)
        }.sorted { ($0["allDay"].bool ? 0 : 1, $0["start"].double ?? 0) < ($1["allDay"].bool ? 0 : 1, $1["start"].double ?? 0) }
    }

    @ViewBuilder private var nextUp: some View {
        let now = Date()
        if let n = events.filter({ !$0["allDay"].bool && ($0["start"].ms ?? .distantPast) > now }).min(by: { ($0["start"].double ?? 0) < ($1["start"].double ?? 0) }),
           let st = n["start"].ms, st.timeIntervalSince(now) < 3 * 86400 {
            HStack(spacing: 12) {
                Image(systemName: "bell.badge.fill").font(.title3).foregroundStyle(Color.origenAccent).symbolEffect(.pulse)
                VStack(alignment: .leading, spacing: 2) {
                    Text("SIGUIENTE · en \(until(st))").font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(Color.origenAccent)
                    Text(n["title"].string ?? "").font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText).lineLimit(1)
                    Text(st.formatted(.dateTime.weekday(.wide).hour().minute()) + ((n["location"].string ?? "").isEmpty ? "" : " · " + (n["location"].string ?? ""))).font(.caption).foregroundStyle(Color.origenDim).lineLimit(1)
                }
                Spacer()
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 18).fill(LinearGradient(colors: [Color.origenAccent.opacity(0.28), Color.origenAccent.opacity(0.06)], startPoint: .leading, endPoint: .trailing)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.origenAccent.opacity(0.35)))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var strip: some View {
        VStack(spacing: 10) {
            HStack {
                Button { dir = .leading; withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { week -= 1; day = cal.date(byAdding: .day, value: -7, to: day)! } } label: { Image(systemName: "chevron.left").frame(width: 34, height: 34) }
                Spacer()
                Text(weekStart.formatted(.dateTime.month(.wide).year()).capitalized).font(.headline).foregroundStyle(Color.origenText).contentTransition(.numericText()).id(week)
                Spacer()
                if week != 0 || !cal.isDateInToday(day) {
                    Button("Hoy") { dir = week > 0 ? .leading : .trailing; withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { week = 0; day = cal.startOfDay(for: Date()) } }
                        .font(.caption.weight(.bold)).transition(.scale.combined(with: .opacity))
                }
                Button { dir = .trailing; withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { week += 1; day = cal.date(byAdding: .day, value: 7, to: day)! } } label: { Image(systemName: "chevron.right").frame(width: 34, height: 34) }
            }
            .foregroundStyle(Color.origenAccent)
            HStack(spacing: 6) {
                ForEach(days, id: \.self) { d in
                    let sel = cal.isDate(d, inSameDayAs: day), today = cal.isDateInToday(d), n = on(d).count
                    Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { day = d } } label: {
                        VStack(spacing: 4) {
                            Text(d.formatted(.dateTime.weekday(.narrow)).uppercased()).font(.caption2.weight(.bold)).foregroundStyle(sel ? Color.black.opacity(0.7) : Color.origenDim)
                            Text(d.formatted(.dateTime.day())).font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(sel ? Color.black : today ? Color.origenAccent : Color.origenText)
                            HStack(spacing: 2) { ForEach(0..<min(n, 3), id: \.self) { _ in Circle().fill(sel ? Color.black.opacity(0.6) : Color.origenAccent).frame(width: 4, height: 4) } }.frame(height: 4)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background { if sel { RoundedRectangle(cornerRadius: 14).fill(Color.origenAccent).shadow(color: Color.origenAccent.opacity(0.5), radius: 8) } else if today { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.origenAccent.opacity(0.5)) } }
                    }.buttonStyle(PressStyle())
                }
            }
            .id(week)
            .transition(.asymmetric(insertion: .move(edge: dir).combined(with: .opacity), removal: .opacity))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.origenAccent.opacity(0.22)))
    }

    private var dayList: some View {
        let list = on(day)
        return VStack(alignment: .leading, spacing: 10) {
            Text(day.formatted(.dateTime.weekday(.wide).day().month(.wide)).capitalized).font(.caption.weight(.bold)).tracking(1.5).foregroundStyle(Color.origenAccent)
            if !loaded { Shimmer() }
            else if list.isEmpty {
                HStack(spacing: 10) { Image(systemName: "sparkles").foregroundStyle(Color.origenAccent); Text("Día libre").foregroundStyle(Color.origenDim) }
                    .padding(.vertical, 22).frame(maxWidth: .infinity).transition(.opacity)
            }
            ForEach(Array(list.enumerated()), id: \.offset) { i, e in EventRow(e: e).stagger(i) }
        }
        .id(day)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private func load() async {
        do {
            let today = cal.startOfDay(for: Date())
            let off0 = cal.dateComponents([.day], from: today, to: weekStart).day ?? 0
            let j = try await hubGET(hub, "app/calendar", ["offset": String(off0 - 7), "days": "21"])
            err = nil
            off = j["off"].string
            let ev = j["events"].array
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { if ev != events { events = ev }; loaded = true }
        } catch { err = (error as? HubError)?.text ?? "Sin conexión con el PC"; loaded = true }
    }
}

struct EventRow: View {
    let e: JSON
    var body: some View {
        let s = e["start"].ms, en = e["end"].ms
        let now = Date(), live = !(e["allDay"].bool) && (s ?? .distantFuture) <= now && (en ?? .distantPast) > now
        let past = (en ?? s ?? .distantFuture) < now && !e["allDay"].bool
        let tint: Color = e["source"].string == "iCloud" ? Color(red: 1, green: 0.72, blue: 0.4) : Color.origenAccent
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                if e["allDay"].bool { Text("todo\nel día").font(.caption2.weight(.semibold)).multilineTextAlignment(.trailing) }
                else {
                    Text(s?.formatted(date: .omitted, time: .shortened) ?? "").font(.footnote.weight(.semibold).monospacedDigit())
                    if let en, let s, en > s { Text(en.formatted(date: .omitted, time: .shortened)).font(.caption2.monospacedDigit()).foregroundStyle(Color.origenDim) }
                }
            }
            .foregroundStyle(Color.origenText).frame(width: 52, alignment: .trailing)
            Capsule().fill(tint).frame(width: 4).shadow(color: live ? tint : .clear, radius: 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(e["title"].string ?? "(sin título)").font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText)
                    if live { Text("AHORA").font(.caption2.weight(.heavy)).foregroundStyle(.black).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(tint)) }
                    if e["recurring"].bool { Image(systemName: "repeat").font(.caption2).foregroundStyle(Color.origenDim) }
                }
                if let l = e["location"].string, !l.isEmpty { Label(l, systemImage: "mappin.and.ellipse").font(.caption).foregroundStyle(Color.origenDim).lineLimit(1) }
                Text("\(e["calendar"].string ?? "") · \(e["source"].string ?? "")").font(.caption2).foregroundStyle(Color.origenDim.opacity(0.8))
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(live ? 1 : 0.8)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(tint.opacity(live ? 0.6 : 0.15)))
        .opacity(past ? 0.55 : 1)
    }
}

// MARK: - Stripe

struct StripeView: View {
    @EnvironmentObject var hub: HubStore
    @AppStorage("stripeShop") private var shop = ""
    @AppStorage("stripeDays") private var days = "30"
    @State private var shops: [JSON] = []
    @State private var d: JSON?
    @State private var off: String?
    @State private var err: String?
    @State private var tickets: [JSON] = []
    @State private var loading = false
    @State private var chartOn = false

    private let periods = [("1", "Hoy"), ("7", "7 días"), ("30", "30 días"), ("90", "90 días"), ("365", "1 año")]

    var body: some View {
        ZStack {
            OrigenBackground()
            ScrollView {
                VStack(spacing: 14) {
                    PageHeader(title: "Stripe", status: hub.status).padding(.horizontal, 16)
                    if let e = err { OfflineBanner(msg: e).padding(.horizontal, 16) }
                    if shops.count > 1 {
                        Pills(items: shops.map { ($0["id"].string ?? "", $0["name"].string ?? "Tienda", nil) }, sel: $shop)
                    }
                    if let o = off {
                        OffCard(icon: "creditcard.trianglebadge.exclamationmark", title: "Stripe sin conectar", text: o).padding(.horizontal, 16)
                    } else {
                        Pills(items: periods.map { ($0.0, $0.1, nil) }, sel: $days)
                        if let d { content(d).padding(.horizontal, 16) } else if loading || err == nil { Shimmer().padding(.horizontal, 16) }
                    }
                    if !tickets.isEmpty { ticketsCard.padding(.horizontal, 16) }
                }
                .padding(.bottom, 24)
            }
            .refreshable { await Haptics.refresh { await load(); return err == nil } }
        }
        .modifier(LivePoll(every: 90) { await load() })
        .onChange(of: shop) { Task { await load() } }
        .onChange(of: days) { Task { await load() } }
    }

    private func money(_ v: Double?, _ cur: String) -> String {
        (v ?? 0).formatted(.currency(code: cur.isEmpty ? "EUR" : cur).locale(Locale(identifier: "es_ES")).precision(.fractionLength(v ?? 0 >= 1000 ? 0 : 2)))
    }

    @ViewBuilder private func content(_ d: JSON) -> some View {
        let cur = d["currency"].string ?? "EUR"
        let ch = d["change"].double
        VStack(spacing: 14) {
            // hero total
            VStack(alignment: .leading, spacing: 6) {
                Text("VENTAS").font(.caption.weight(.bold)).tracking(2).foregroundStyle(Color.origenAccent)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(money(d["total"].double, cur)).font(.system(size: 40, weight: .bold, design: .rounded)).foregroundStyle(Color.origenText)
                        .contentTransition(.numericText(value: d["total"].double ?? 0)).minimumScaleFactor(0.5).lineLimit(1)
                    if let ch {
                        Label(String(format: "%+.0f%%", ch), systemImage: ch >= 0 ? "arrow.up.right" : "arrow.down.right")
                            .font(.subheadline.weight(.bold)).foregroundStyle(ch >= 0 ? Color.origenOK : .red)
                            .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill((ch >= 0 ? Color.origenOK : .red).opacity(0.15)))
                    }
                }
                Text("frente a los \(days == "1" ? "ayer" : days + " días anteriores")").font(.caption).foregroundStyle(Color.origenDim)
                let series = d["series"].array
                if series.count > 1 {
                    Chart(Array(series.enumerated()), id: \.offset) { i, s in
                        AreaMark(x: .value("d", i), y: .value("€", chartOn ? (s["amount"].double ?? 0) : 0))
                            .foregroundStyle(LinearGradient(colors: [Color.origenAccent.opacity(0.45), Color.origenAccent.opacity(0.02)], startPoint: .top, endPoint: .bottom)).interpolationMethod(.monotone)
                        LineMark(x: .value("d", i), y: .value("€", chartOn ? (s["amount"].double ?? 0) : 0))
                            .foregroundStyle(Color.origenAccent).lineStyle(StrokeStyle(lineWidth: 2.5)).interpolationMethod(.monotone)
                    }
                    .chartXAxis(.hidden).chartYAxis { AxisMarks(position: .trailing) { _ in AxisGridLine().foregroundStyle(Color.white.opacity(0.06)); AxisValueLabel().foregroundStyle(Color.origenDim) } }
                    .frame(height: 150).padding(.top, 6)
                    .onAppear { withAnimation(.spring(response: 0.9, dampingFraction: 0.85).delay(0.1)) { chartOn = true } }
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 22).fill(LinearGradient(colors: [Color(red: 0.2, green: 0.07, blue: 0.03), Color(red: 0.1, green: 0.04, blue: 0.02)], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.origenAccent.opacity(0.3)))
            .stagger(0)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                Kpi(l: "Pedidos", v: d["orders"].string ?? "0", icon: "bag.fill").stagger(1)
                Kpi(l: "Ticket medio", v: money(d["avg"].double, cur), icon: "chart.bar.fill").stagger(2)
                Kpi(l: "Clientes", v: d["customers"].string ?? "0", icon: "person.2.fill").stagger(3)
                Kpi(l: "Nuevos", v: d["newCustomers"].string ?? "0", icon: "person.badge.plus").stagger(4)
                Kpi(l: "Reembolsos", v: money(d["refunds"].double, cur), icon: "arrow.uturn.backward", warn: (d["refunds"].double ?? 0) > 0).stagger(5)
                Kpi(l: "Fallidos", v: d["failed"].string ?? "0", icon: "xmark.octagon", warn: (d["failed"].int ?? 0) > 0).stagger(6)
            }

            if !d["available"].array.isEmpty || !d["pending"].array.isEmpty {
                Card(title: "Saldo") {
                    ForEach(Array(d["available"].array.enumerated()), id: \.offset) { _, b in KV(k: "Disponible", v: money(b["amount"].double, b["currency"].string ?? cur), state: "ok") }
                    ForEach(Array(d["pending"].array.enumerated()), id: \.offset) { _, b in KV(k: "Pendiente", v: money(b["amount"].double, b["currency"].string ?? cur)) }
                }.stagger(7)
            }

            if !d["disputes"].array.isEmpty {
                Card(title: "Disputas abiertas") {
                    ForEach(Array(d["disputes"].array.enumerated()), id: \.offset) { _, x in
                        Link(destination: URL(string: "https://dashboard.stripe.com/disputes/\(x["id"].string ?? "")")!) {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(money(x["amount"].double, cur)) · \(x["reason"].string ?? "")").font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText)
                                    if let due = x["due"].ms, (x["due"].double ?? 0) > 0 { Text("Responder antes de \(due.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.red) }
                                }
                                Spacer(); Image(systemName: "arrow.up.right").foregroundStyle(Color.origenAccent)
                            }
                        }
                    }
                }.stagger(8)
            }

            let prods = d["products"].array
            if !prods.isEmpty {
                Card(title: "Productos") {
                    let top = prods.compactMap { $0["amount"].double }.max() ?? 1
                    ForEach(Array(prods.enumerated()), id: \.offset) { i, p in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text(p["name"].string ?? "").font(.subheadline).foregroundStyle(Color.origenText).lineLimit(1); Spacer(); Text("\(p["qty"].int ?? 0)× · \(money(p["amount"].double, cur))").font(.caption.monospacedDigit()).foregroundStyle(Color.origenDim) }
                            Bar(pct: chartOn ? 100 * (p["amount"].double ?? 0) / max(top, 0.01) : 0)
                        }.stagger(i)
                    }
                }
            }

            let hrs = d["hours"].array.compactMap { $0.double }
            if hrs.reduce(0, +) > 0 {
                Card(title: "Hora de compra") {
                    Chart(Array(hrs.enumerated()), id: \.offset) { h, n in
                        BarMark(x: .value("h", h), y: .value("n", chartOn ? n : 0)).foregroundStyle(n == hrs.max() ? Color.origenAccent : Color.origenAccent.opacity(0.4)).cornerRadius(3)
                    }
                    .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) { _ in AxisValueLabel().foregroundStyle(Color.origenDim) } }
                    .chartYAxis(.hidden).frame(height: 110)
                }
            }
            let wd = d["weekdays"].array.compactMap { $0.double }
            if wd.reduce(0, +) > 0 {
                Card(title: "Día de la semana") {
                    let names = ["L", "M", "X", "J", "V", "S", "D"]
                    Chart(Array(wd.enumerated()), id: \.offset) { i, n in
                        BarMark(x: .value("d", names[min(i, 6)]), y: .value("n", chartOn ? n : 0)).foregroundStyle(n == wd.max() ? Color.origenAccent : Color.origenAccent.opacity(0.4)).cornerRadius(4)
                    }
                    .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Color.origenDim) } }
                    .chartYAxis(.hidden).frame(height: 110)
                }
            }

            let countries = d["countries"].array
            if !countries.isEmpty {
                Card(title: "Países") {
                    ForEach(Array(countries.prefix(8).enumerated()), id: \.offset) { _, c in
                        HStack {
                            Text(flag(c["code"].string ?? "")).font(.title3)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Locale(identifier: "es_ES").localizedString(forRegionCode: c["code"].string ?? "") ?? (c["code"].string ?? "")).font(.subheadline).foregroundStyle(Color.origenText)
                                let cities = c["cities"].array.compactMap { $0.string }
                                if !cities.isEmpty { Text(cities.joined(separator: " · ")).font(.caption2).foregroundStyle(Color.origenDim) }
                            }
                            Spacer()
                            Text("\(c["orders"].int ?? 0) · \(money(c["amount"].double, cur))").font(.caption.monospacedDigit()).foregroundStyle(Color.origenText)
                        }
                    }
                }
            }
            let methods = d["methods"].array
            if !methods.isEmpty {
                Card(title: "Métodos de pago") {
                    HStack { ForEach(Array(methods.prefix(5).enumerated()), id: \.offset) { _, m in
                        VStack(spacing: 2) { Text(m["n"].string ?? "0").font(.headline.monospacedDigit()).foregroundStyle(Color.origenText); Text((m["name"].string ?? "").capitalized).font(.caption2).foregroundStyle(Color.origenDim) }.frame(maxWidth: .infinity)
                    } }
                }
            }

            let recent = d["recent"].array
            Card(title: "Últimas ventas") {
                if recent.isEmpty { Text("Sin ventas en este periodo").font(.footnote).foregroundStyle(Color.origenDim) }
                ForEach(Array(recent.enumerated()), id: \.offset) { i, r in
                    HStack(spacing: 10) {
                        ZStack { Circle().fill(Color.origenAccent.opacity(0.18)); Text(flag(r["country"].string ?? "")).font(.footnote) }.frame(width: 30, height: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r["name"].string ?? "Cliente").font(.subheadline).foregroundStyle(Color.origenText).lineLimit(1)
                            Text("\(shortWhen(r["at"].ms))\((r["desc"].string ?? "").isEmpty ? "" : " · " + (r["desc"].string ?? ""))").font(.caption2).foregroundStyle(Color.origenDim).lineLimit(1)
                        }
                        Spacer()
                        Text(money(r["amount"].double, cur)).font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(r["refunded"].bool ? .red : Color.origenOK).strikethrough(r["refunded"].bool)
                    }.stagger(i)
                }
            }
        }
    }

    private var ticketsCard: some View {
        Card(title: "Tickets y disputas") {
            ForEach(Array(tickets.prefix(10).enumerated()), id: \.offset) { i, t in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: t["kind"].string == "dispute" ? "exclamationmark.shield.fill" : t["kind"].string == "cp" ? "bubble.left.and.bubble.right.fill" : "envelope.fill").foregroundStyle(t["kind"].string == "dispute" ? .red : Color.origenAccent).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t["subject"].string ?? "").font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText).lineLimit(1)
                        Text("\(t["from"].string ?? "") · \(shortWhen(t["at"].ms))").font(.caption2).foregroundStyle(Color.origenDim).lineLimit(1)
                        if let s = t["snippet"].string, !s.isEmpty { Text(s).font(.caption).foregroundStyle(Color.origenDim).lineLimit(2) }
                    }
                    Spacer(minLength: 0)
                    if let u = URL(string: t["url"].string ?? "") { Link(destination: u) { Image(systemName: "arrow.up.right").foregroundStyle(Color.origenAccent) } }
                }.stagger(i)
            }
        }
    }

    private func flag(_ code: String) -> String {
        guard code.count == 2 else { return "🌐" }
        var s = ""
        for u in code.uppercased().unicodeScalars { if let x = UnicodeScalar(127397 + u.value) { s.unicodeScalars.append(x) } }
        return s
    }

    private func load() async {
        loading = true; defer { loading = false }
        do {
            if shops.isEmpty || d == nil {
                let s = try await hubGET(hub, "app/shops")
                shops = s["shops"].array
                if !shops.contains(where: { $0["id"].string == shop }) { shop = shops.first?["id"].string ?? "" }
            }
            var p = ["days": days]
            if !shop.isEmpty { p["shop"] = shop }
            let j = try await hubGET(hub, "app/shop", p, timeout: 60)
            err = nil
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
                if let o = j["off"].string { off = o; d = nil } else { off = nil; if j != d { d = j } }
            }
            if let t = try? await hubGET(hub, "app/tickets"), t["off"].isNull { withAnimation { tickets = t["items"].array } }
        } catch { err = (error as? HubError)?.text ?? "Sin conexión con el PC" }
    }
}

struct Kpi: View {
    let l: String, v: String, icon: String
    var warn = false
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.footnote).foregroundStyle(warn ? Color.yellow : Color.origenAccent).frame(width: 28, height: 28).background(Circle().fill((warn ? Color.yellow : Color.origenAccent).opacity(0.14)))
            VStack(alignment: .leading, spacing: 1) {
                Text(l.uppercased()).font(.caption2.weight(.semibold)).tracking(0.8).foregroundStyle(Color.origenDim)
                Text(v).font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(Color.origenText).minimumScaleFactor(0.6).lineLimit(1).contentTransition(.numericText())
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.origenAccent.opacity(0.18)))
    }
}

// MARK: - Custom tab bar (8 tabs don't fit the system one)

struct OrigenTabBar: View {
    @Binding var tab: String
    let items: [(id: String, label: String, icon: String, badge: Int)]
    @Namespace private var ns
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(items, id: \.id) { it in
                        let sel = tab == it.id
                        Button { withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { tab = it.id; proxy.scrollTo(it.id, anchor: .center) } } label: {
                            HStack(spacing: 6) {
                                Image(systemName: it.icon).font(.system(size: 17, weight: sel ? .semibold : .regular))
                                    .symbolEffect(.bounce, value: sel)
                                    .overlay(alignment: .topTrailing) {
                                        if it.badge > 0 && !sel {
                                            Text(it.badge > 99 ? "99+" : "\(it.badge)").font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
                                                .padding(.horizontal, 4).padding(.vertical, 1).background(Capsule().fill(Color.origenAccent)).offset(x: 10, y: -8)
                                                .transition(.scale)
                                        }
                                    }
                                if sel { Text(it.label).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize().transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading))) }
                            }
                            .foregroundStyle(sel ? Color.black : Color.origenDim)
                            .padding(.horizontal, sel ? 14 : 11).frame(height: 42)
                            .background { if sel { Capsule().fill(Color.origenAccent).matchedGeometryEffect(id: "tab", in: ns).shadow(color: Color.origenAccent.opacity(0.55), radius: 10) } }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(PressStyle())
                        .id(it.id)
                    }
                }
                .padding(.horizontal, 8)
            }
            .onAppear { proxy.scrollTo(tab, anchor: .center) }
            .onChange(of: tab) { withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) { proxy.scrollTo(tab, anchor: .center) } }
        }
        .frame(height: 58)
        .background(Capsule().fill(.ultraThinMaterial).overlay(Capsule().fill(Color.origenBG.opacity(0.55))))
        .overlay(Capsule().strokeBorder(Color.origenAccent.opacity(0.25)))
        .clipShape(Capsule())
        .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
        .padding(.horizontal, 12)
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: tab)
        .sensoryFeedback(.impact(weight: .light), trigger: tab)
    }
}

/// Hides the system tab bar and leaves room for ours.
struct OrigenTabPage: ViewModifier {
    @EnvironmentObject var motion: PageMotion
    func body(content: Content) -> some View {
        content.toolbar(.hidden, for: .tabBar).safeAreaInset(edge: .bottom) { Color.clear.frame(height: 66) }
            .background(GeometryReader { g in
                let x = g.frame(in: .global).minX
                Color.clear.onChange(of: x) { if abs(x) > 1 { motion.ping() } }   // page is sliding under the finger
            })
    }
}

/// Shows the page dots while pages move, hides them 0.8 s after.
@MainActor
final class PageMotion: ObservableObject {
    @Published var visible = false
    private var hide: Task<Void, Never>?
    func ping() {
        if !visible { withAnimation(.easeOut(duration: 0.18)) { visible = true } }
        hide?.cancel()
        hide = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.35)) { self?.visible = false }
        }
    }
}

struct PageDots: View {
    let count: Int, index: Int
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { i in
                Capsule().fill(i == index ? Color.origenAccent : Color.origenText.opacity(0.35))
                    .frame(width: i == index ? 18 : 6, height: 6)
                    .shadow(color: i == index ? Color.origenAccent.opacity(0.7) : .clear, radius: 4)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(.ultraThinMaterial))
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: index)
    }
}

/// One place for all haptics.
@MainActor
enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func soft() { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
    static func select() { UISelectionFeedbackGenerator().selectionChanged() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    /// Pull-to-refresh: soft bump when it starts, success / error when it ends.
    static func refresh(_ work: () async -> Bool) async {
        soft()
        if await work() { success() } else { error() }
    }
}


/// Banner reminding to reinstall before the 7-day free signing runs out.
struct ReinstallBanner: View {
    let info: JSON
    @Binding var hidden: Bool
    var body: some View {
        let exp = info["expiresAt"].ms
        HStack(spacing: 10) {
            Image(systemName: "arrow.clockwise.circle.fill").font(.title3).foregroundStyle(info["expired"].bool ? .red : Color.yellow).symbolEffect(.pulse)
            VStack(alignment: .leading, spacing: 1) {
                Text(info["expired"].bool ? "La app ha caducado" : "Reinstala ATRIO pronto").font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText)
                Text("Caduca en \(until(exp)). Enchufa el iPhone al PC y abre «Reinstalar ATRIO».").font(.caption).foregroundStyle(Color.origenDim)
            }
            Spacer(minLength: 0)
            Button { withAnimation(.spring) { hidden = true } } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Color.origenDim) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.yellow.opacity(0.4)))
        .padding(.horizontal, 12)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

// MARK: - Mi tienda (website admin: support tickets, reviews, votes)

@MainActor
func hubPOST(_ path: String, _ body: [String: Any], timeout: TimeInterval = 45) async throws -> JSON {
    let config = ClaudeConfig.load()
    guard !config.channelToken.isEmpty else { throw HubError.msg("Vincula la app con tu PC (Sistemas → Vincular).") }
    guard let url = URL(string: config.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + path) else { throw HubError.msg("Dirección mal formada") }
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.httpMethod = "POST"
    req.setValue("Bearer \(config.channelToken)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, resp) = try await URLSession.shared.data(for: req)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    let j = (try? JSONDecoder().decode(JSON.self, from: data)) ?? .null
    if code == 401 { Unlink.trigger(); throw HubError.msg("Desvinculado desde el PC") }
    if code == 404 { throw HubError.msg("Reinicia VisionClaude en el PC para activar esto.") }
    if let e = j["off"].string ?? j["error"].string { throw HubError.msg(e) }
    guard (200..<300).contains(code) else { throw HubError.msg("Error \(code)") }
    return j
}

func cpStatus(_ s: String?) -> (String, Color) {
    switch s {
    case "open": return ("Abierto", Color.origenAccent)
    case "waiting": return ("Esperando", Color.yellow)
    case "closed": return ("Cerrado", Color.origenDim)
    default: return (s ?? "", Color.origenDim)
    }
}
func unixDate(_ j: JSON) -> Date? { j.double.map { Date(timeIntervalSince1970: $0 > 1e11 ? $0 / 1000 : $0) } ?? j.date }

struct MyShopView: View {
    @EnvironmentObject var hub: HubStore
    @AppStorage("cpSection") private var section = "tickets"
    @AppStorage("cpFilter") private var filter = "active"
    @State private var o: JSON?
    @State private var votes: JSON?
    @State private var off: String?
    @State private var err: String?
    @State private var open: Int?

    var body: some View {
        ZStack {
            OrigenBackground()
            ScrollView {
                VStack(spacing: 14) {
                    PageHeader(title: "Mi tienda", status: hub.status).padding(.horizontal, 16)
                    if let e = err { OfflineBanner(msg: e).padding(.horizontal, 16) }
                    if let off {
                        OffCard(icon: "storefront", title: "Mi tienda sin conectar", text: "\(off)\nEn el PC: ATRIO → Conexiones → Mi tienda, con tu usuario de admin.").padding(.horizontal, 16)
                    } else if let o {
                        kpis(o).padding(.horizontal, 16)
                        Pills(items: [("tickets", "Tickets", openCount), ("reviews", "Reseñas", o["pending"].array.count), ("votes", "Votos", nil)], sel: $section)
                        Group {
                            switch section {
                            case "reviews": reviews(o)
                            case "votes": votesView
                            default: tickets(o)
                            }
                        }
                        .padding(.horizontal, 16)
                        .id(section)
                        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                    } else { Shimmer().padding(.horizontal, 16) }
                }
                .padding(.bottom, 24)
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: section)
            }
            .refreshable { await Haptics.refresh { await load(); return err == nil } }
        }
        .modifier(LivePoll(every: 45) { await load() })
        .onChange(of: section) { if section == "votes" { Task { await loadVotes() } } }
        .sheet(item: Binding(get: { open.map { TicketRef(id: $0) } }, set: { open = $0?.id })) { r in
            TicketDetail(id: r.id) { Task { await load() } }.presentationBackground(Color.origenBG).presentationDragIndicator(.visible)
        }
    }

    private var openCount: Int { (o?["tickets"].array ?? []).filter { $0["status"].string == "open" }.count }

    private func kpis(_ o: JSON) -> some View {
        let c = o["counts"]
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            Kpi(l: "Abiertos", v: "\(openCount)", icon: "bubble.left.and.exclamationmark.bubble.right.fill", warn: openCount > 0).stagger(0)
            Kpi(l: "Pedidos", v: c["orders"].string ?? "0", icon: "shippingbox.fill").stagger(1)
            Kpi(l: "Clientes", v: c["customers"].string ?? "0", icon: "person.2.fill").stagger(2)
            Kpi(l: "Suscriptores", v: c["subscribers"].string ?? "0", icon: "envelope.open.fill").stagger(3)
        }
    }

    @ViewBuilder private func tickets(_ o: JSON) -> some View {
        let all = o["tickets"].array.sorted { a, b in
            let ra = a["status"].string == "open" ? 0 : a["status"].string == "waiting" ? 1 : 2
            let rb = b["status"].string == "open" ? 0 : b["status"].string == "waiting" ? 1 : 2
            return ra != rb ? ra < rb : (a["updated"].double ?? 0) > (b["updated"].double ?? 0)
        }
        let list = filter == "active" ? all.filter { $0["status"].string != "closed" } : filter == "closed" ? all.filter { $0["status"].string == "closed" } : all
        VStack(spacing: 10) {
            Picker("", selection: $filter.animation(.spring(response: 0.4))) {
                Text("Activos").tag("active"); Text("Cerrados").tag("closed"); Text("Todos").tag("all")
            }.pickerStyle(.segmented).sensoryFeedback(.selection, trigger: filter)
            if list.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 38)).foregroundStyle(Color.origenOK).symbolEffect(.bounce, value: list.count)
                    Text(filter == "active" ? "Sin tickets pendientes" : "Nada aquí").foregroundStyle(Color.origenDim)
                }.padding(34)
            }
            ForEach(Array(list.enumerated()), id: \.element.idKey) { i, t in
                Button { open = t["id"].int } label: { TicketRow(t: t) }.buttonStyle(PressStyle()).stagger(i)
            }
        }
    }

    @ViewBuilder private func reviews(_ o: JSON) -> some View {
        let p = o["pending"].array
        VStack(spacing: 10) {
            if p.isEmpty { Text("No hay reseñas esperando revisión").foregroundStyle(Color.origenDim).padding(30) }
            ForEach(Array(p.enumerated()), id: \.offset) { i, r in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 2) {
                        ForEach(0..<5, id: \.self) { k in Image(systemName: k < (r["rating"].int ?? 0) ? "star.fill" : "star").font(.caption).foregroundStyle(Color.yellow) }
                        Spacer()
                        Text(shortWhen(unixDate(r["created"]))).font(.caption2).foregroundStyle(Color.origenDim)
                    }
                    Text("\(r["name"].string ?? r["author"].string ?? "Cliente") · \(r["productName"].string ?? r["product"].string ?? "")\(r["verified"].bool ? " · ✓ compra verificada" : "")").font(.caption.weight(.semibold)).foregroundStyle(Color.origenAccent)
                    if let t = r["title"].string, !t.isEmpty { Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText) }
                    Text(r["body"].string ?? r["text"].string ?? r["comment"].string ?? "").font(.footnote).foregroundStyle(Color.origenText.opacity(0.9))
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(0.85)))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.origenAccent.opacity(0.18)))
                .stagger(i)
            }
            Text("Aprobar o rechazar reseñas: en ATRIO del PC. \(o["approved"].array.count) publicadas.").font(.caption).foregroundStyle(Color.origenDim).padding(.top, 4)
        }
    }

    @ViewBuilder private var votesView: some View {
        if let v = votes {
            let items = v["items"].array
            let top = items.map { ($0["like"].double ?? 0) + ($0["dislike"].double ?? 0) }.max() ?? 1
            Card(title: "Ronda actual · \(v["people"].int ?? 0) personas") {
                if items.isEmpty { Text("Aún no hay votos").font(.footnote).foregroundStyle(Color.origenDim) }
                ForEach(Array(items.enumerated()), id: \.offset) { i, x in
                    VoteRow(x: x, top: max(top, 1), rank: i + 1).stagger(i)
                }
            }
            let past = v["past"].array
            if !past.isEmpty {
                Card(title: "Rondas anteriores") {
                    ForEach(Array(past.enumerated()), id: \.offset) { _, r in
                        DisclosureGroup {
                            let its = r["items"].array
                            let t = its.map { ($0["like"].double ?? 0) + ($0["dislike"].double ?? 0) }.max() ?? 1
                            ForEach(Array(its.enumerated()), id: \.offset) { i, x in VoteRow(x: x, top: max(t, 1), rank: i + 1) }
                        } label: {
                            Text("\(r["label"].string ?? "Ronda") · \(r["people"].int ?? 0) personas").font(.subheadline).foregroundStyle(Color.origenText)
                        }
                    }
                }
            }
        } else { Shimmer().task { await loadVotes() } }
    }

    private func load() async {
        do {
            let j = try await hubGET(hub, "app/cp/overview")
            err = nil
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                if let x = j["off"].string { off = x; o = nil } else { off = nil; if j != o { o = j } }
            }
            if section == "votes" { await loadVotes() }
        } catch { err = (error as? HubError)?.text ?? "Sin conexión con el PC" }
    }
    private func loadVotes() async {
        if let v = try? await hubGET(hub, "app/cp/votes"), v["off"].isNull { withAnimation(.spring) { votes = v } }
    }
}

struct TicketRef: Identifiable { let id: Int }

struct VoteRow: View {
    let x: JSON, top: Double, rank: Int
    @State private var on = false
    var body: some View {
        let like = x["like"].double ?? 0, dis = x["dislike"].double ?? 0
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("\(rank)").font(.caption.weight(.heavy).monospacedDigit()).foregroundStyle(rank == 1 ? Color.black : Color.origenAccent)
                    .frame(width: 22, height: 22).background(Circle().fill(rank == 1 ? Color.origenAccent : Color.origenAccent.opacity(0.15)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(x["name"].string ?? x["id"].string ?? "").font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText).lineLimit(1)
                    if let s = x["street"].string, !s.isEmpty { Text(s).font(.caption2).foregroundStyle(Color.origenDim).lineLimit(1) }
                }
                Spacer()
                Label("\(Int(like))", systemImage: "hand.thumbsup.fill").font(.caption.monospacedDigit()).foregroundStyle(Color.origenOK)
                Label("\(Int(dis))", systemImage: "hand.thumbsdown.fill").font(.caption.monospacedDigit()).foregroundStyle(.red.opacity(0.8))
            }
            GeometryReader { g in
                HStack(spacing: 2) {
                    Capsule().fill(Color.origenOK).frame(width: on ? g.size.width * like / top : 0)
                    Capsule().fill(Color.red.opacity(0.7)).frame(width: on ? g.size.width * dis / top : 0)
                    Spacer(minLength: 0)
                }
            }.frame(height: 6)
        }
        .padding(.vertical, 4)
        .onAppear { withAnimation(.spring(response: 0.8, dampingFraction: 0.8).delay(Double(min(rank, 10)) * 0.05)) { on = true } }
    }
}

struct TicketRow: View {
    let t: JSON
    var body: some View {
        let st = cpStatus(t["status"].string)
        let fromCustomer = t["lastBy"].string != "support"
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(st.1.opacity(0.22))
                Text(initials(t["name"].string ?? t["email"].string ?? "?")).font(.caption.weight(.bold)).foregroundStyle(Color.origenText)
            }.frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(t["name"].string ?? t["email"].string ?? "").font(.subheadline.weight(.semibold)).foregroundStyle(Color.origenText).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(shortWhen(unixDate(t["updated"]))).font(.caption2.monospacedDigit()).foregroundStyle(Color.origenDim)
                }
                Text(t["subject"].string ?? "").font(.footnote.weight(.semibold)).foregroundStyle(Color.origenText.opacity(0.92)).lineLimit(1)
                HStack(spacing: 4) {
                    Image(systemName: fromCustomer ? "arrowshape.turn.up.left.fill" : "checkmark").font(.system(size: 9)).foregroundStyle(fromCustomer ? Color.origenAccent : Color.origenDim)
                    Text(t["last"].string ?? "").font(.caption).foregroundStyle(Color.origenDim).lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text(st.0.uppercased()).font(.system(size: 9, weight: .heavy)).tracking(0.8).foregroundStyle(st.1)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(st.1.opacity(0.15)))
                    if let ref = t["ref"].string { Text("#\(ref)").font(.caption2.monospaced()).foregroundStyle(Color.origenDim) }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.12, green: 0.045, blue: 0.025).opacity(t["status"].string == "closed" ? 0.6 : 0.92)))
        .overlay(alignment: .leading) { if t["status"].string == "open" { Capsule().fill(Color.origenAccent).frame(width: 3).padding(.vertical, 14).shadow(color: Color.origenAccent, radius: 4) } }
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(st.1.opacity(0.22)))
        .contentShape(Rectangle())
    }
}

struct TicketDetail: View {
    let id: Int
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var d: JSON?
    @State private var err: String?
    @State private var text = ""
    @State private var sending = false
    @State private var confirmReturn: String?
    @FocusState private var focus: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let d {
                            header(d)
                            if !d["orders"].array.isEmpty { orders(d) }
                            if d["ret"].string == "pending" { returnCard }
                            else if let r = d["ret"].string, !r.isEmpty { Label(r == "approved" ? "Devolución aprobada" : "Devolución rechazada", systemImage: "arrow.uturn.backward.circle").font(.footnote).foregroundStyle(Color.origenDim) }
                            ForEach(Array(d["messages"].array.enumerated()), id: \.offset) { i, m in Bubble(m: m).stagger(i) }
                        } else if err == nil { Shimmer() }
                        if let err { Text(err).font(.footnote).foregroundStyle(.red) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: d?["messages"].array.count ?? 0) { withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
            }
            .background(OrigenBackground())
            .safeAreaInset(edge: .bottom) { composer }
            .navigationTitle(d?["name"].string ?? "Ticket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if let s = d?["status"].string {
                        Button(s == "closed" ? "Reabrir" : "Cerrar ticket") { Task { await act(["action": s == "closed" ? "reopen" : "close"], done: s == "closed" ? "Ticket reabierto" : "Ticket cerrado") } }
                            .disabled(sending)
                    }
                }
            }
            .confirmationDialog(confirmReturn == "return_approve" ? "¿Aprobar la devolución y enviar el mensaje?" : "¿Rechazar la devolución y enviar el mensaje?", isPresented: Binding(get: { confirmReturn != nil }, set: { if !$0 { confirmReturn = nil } }), titleVisibility: .visible) {
                Button(confirmReturn == "return_approve" ? "Aprobar y enviar" : "Rechazar y enviar", role: confirmReturn == "return_deny" ? .destructive : nil) {
                    if let a = confirmReturn { Task { await act(["action": a, "text": text], done: a == "return_approve" ? "Devolución aprobada" : "Devolución rechazada", clear: true) } }
                }
            }
        }
        .tint(.origenAccent)
        .task { await load() }
    }

    private func header(_ d: JSON) -> some View {
        let st = cpStatus(d["status"].string)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(d["email"].string ?? "").font(.footnote).foregroundStyle(Color.origenDim).textSelection(.enabled)
                Spacer()
                Text(st.0.uppercased()).font(.system(size: 10, weight: .heavy)).foregroundStyle(st.1).padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(st.1.opacity(0.15)))
                    .contentTransition(.opacity)
            }
            if let o = d["ord"].string, !o.isEmpty { Text("Pedido \(o)").font(.caption.monospaced()).foregroundStyle(Color.origenAccent) }
        }
    }

    private func orders(_ d: JSON) -> some View {
        Card(title: "Pedidos del cliente") {
            ForEach(Array(d["orders"].array.enumerated()), id: \.offset) { _, o in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(itemsText(o["items"])).font(.footnote).foregroundStyle(Color.origenText).lineLimit(2)
                        Text(unixDate(o["created"])?.formatted(date: .abbreviated, time: .omitted) ?? "").font(.caption2).foregroundStyle(Color.origenDim)
                    }
                    Spacer()
                    Text(((o["amount"].double ?? 0) / 100).formatted(.currency(code: "EUR").locale(Locale(identifier: "es_ES")))).font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(Color.origenText)
                }
            }
        }
    }
    private func itemsText(_ j: JSON) -> String {
        if let s = j.string { return s }
        let a = j.array.map { x -> String in
            if let s = x.string { return s }
            let n = x["name"].string ?? x["title"].string ?? x["description"].string ?? "Artículo"
            let q = x["qty"].int ?? x["quantity"].int ?? 1
            return q > 1 ? "\(q)× \(n)" : n
        }
        return a.isEmpty ? "Pedido" : a.joined(separator: ", ")
    }

    private var returnCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Devolución pendiente", systemImage: "arrow.uturn.backward.circle.fill").font(.subheadline.weight(.bold)).foregroundStyle(Color.yellow)
            Text("Escribe abajo las instrucciones o el motivo y elige:").font(.caption).foregroundStyle(Color.origenDim)
            HStack(spacing: 10) {
                Button { Haptics.warning(); confirmReturn = "return_approve" } label: { Text("Aprobar").frame(maxWidth: .infinity, minHeight: 38).background(RoundedRectangle(cornerRadius: 12).fill(Color.origenOK.opacity(0.2))) }.foregroundStyle(Color.origenOK)
                Button { Haptics.warning(); confirmReturn = "return_deny" } label: { Text("Rechazar").frame(maxWidth: .infinity, minHeight: 38).background(RoundedRectangle(cornerRadius: 12).fill(Color.red.opacity(0.18))) }.foregroundStyle(.red)
            }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.yellow.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.yellow.opacity(0.35)))
    }

    private var composer: some View {
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("", text: $text, prompt: Text("Responder al cliente…").foregroundColor(Color.origenDim), axis: .vertical)
                    .lineLimit(1...6).focused($focus).foregroundStyle(Color.origenText)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.origenAccent.opacity(focus ? 0.5 : 0.18)))
                Button { Task { await act(["action": "reply", "text": text], done: "Respuesta enviada", clear: true) } } label: {
                    ZStack {
                        Circle().fill(empty ? Color.white.opacity(0.08) : Color.origenAccent).frame(width: 42, height: 42)
                        if sending { ProgressView().tint(.black) } else { Image(systemName: "arrow.up").font(.headline.weight(.bold)).foregroundStyle(empty ? Color.origenDim : Color.black) }
                    }
                }
                .disabled(empty || sending)
                .buttonStyle(PressStyle())
            }
            if !empty && d?["status"].string != "closed" {
                Button { Task { await act(["action": "reply", "text": text, "close": true], done: "Respondido y cerrado", clear: true) } } label: {
                    Text("Enviar y cerrar el ticket").font(.caption.weight(.semibold))
                }
                .disabled(sending).frame(maxWidth: .infinity, alignment: .trailing)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .animation(.spring(response: 0.35), value: empty)
    }

    private func load() async {
        do { let j = try await hubGET(HubStore(), "app/cp/tickets/\(id)"); if let o = j["off"].string { err = o } else { err = nil; withAnimation(.spring) { d = j } } }
        catch { err = (error as? HubError)?.text ?? "No se pudo abrir" }
    }

    private func act(_ body: [String: Any], done: String, clear: Bool = false) async {
        sending = true; defer { sending = false }
        do {
            _ = try await hubPOST("app/cp/tickets/\(id)", body)
            if clear { text = ""; focus = false }
            err = nil
            await load()
            changed()
            withAnimation { err = nil }
            Haptics.success()
            _ = done
        } catch { err = (error as? HubError)?.text ?? "No se pudo enviar"; Haptics.error() }
    }
}

struct Bubble: View {
    let m: JSON
    var body: some View {
        let me = m["author"].string == "support"
        HStack {
            if me { Spacer(minLength: 40) }
            VStack(alignment: me ? .trailing : .leading, spacing: 4) {
                Text(m["body"].string ?? "").font(.callout).foregroundStyle(me ? Color.black : Color.origenText).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 18).fill(me ? Color.origenAccent : Color(red: 0.16, green: 0.06, blue: 0.035)))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(me ? Color.clear : Color.origenAccent.opacity(0.2)))
                Text("\(me ? "Tú" : "Cliente") · \(unixDate(m["created"])?.formatted(date: .abbreviated, time: .shortened) ?? "")").font(.caption2).foregroundStyle(Color.origenDim)
            }
            if !me { Spacer(minLength: 40) }
        }
    }
}
