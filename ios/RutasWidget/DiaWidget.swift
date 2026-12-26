import WidgetKit
import SwiftUI
import EventKit

// «Mi día»: work hours, weather, what is left of the day and today's reminders. Everything is read on the iPhone
// (EventKit and Open-Meteo), so it works with the PC off. The rules are in DiaCore.swift.

private let hielo = Color(red: 169/255, green: 201/255, blue: 1)
private let azul = Color(red: 127/255, green: 184/255, blue: 1)
private let ambar = Color(red: 1, green: 190/255, blue: 112/255)

private extension Color {
    init(hex: String) {
        let v = UInt64(hex.dropFirst(), radix: 16) ?? 0x7fb8ff
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}
private func hub(_ pagina: String) -> URL { URL(string: "origen://hub/trabajo/" + pagina)! }

// MARK: Data

struct DiaEntrada: TimelineEntry { let date: Date; let datos: DiaDatos }

enum DiaFuente {
    /// Madrid, the same point the ATRIO hub uses.
    private static let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=39.57&longitude=2.65&hourly=temperature_2m,precipitation_probability,weather_code,is_day&timezone=Europe%2FMadrid&timeformat=unixtime&forecast_days=3")!
    private static let clave = "diaHoras", claveFecha = "diaHorasFecha"

    static var calendario: Calendar { var c = Calendar.current; c.locale = Locale(identifier: "es_ES"); return c }

    private static func hex(_ c: CGColor?, _ otro: String) -> String {
        guard let c, let s = CGColorSpace(name: CGColorSpace.sRGB), let x = c.converted(to: s, intent: .defaultIntent, options: nil)?.components, x.count >= 3 else { return otro }
        return String(format: "#%02x%02x%02x", Int(max(0, min(1, x[0])) * 255), Int(max(0, min(1, x[1])) * 255), Int(max(0, min(1, x[2])) * 255))
    }

    private static func horas() async -> [DiaHora] {
        let u = UserDefaults.standard
        let guardadas = u.data(forKey: clave).flatMap { try? JSONDecoder().decode([DiaHora].self, from: $0) } ?? []
        if !guardadas.isEmpty, let f = u.object(forKey: claveFecha) as? Date, abs(f.timeIntervalSinceNow) < 25 * 60 { return guardadas }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (d, x) = try? await URLSession.shared.data(for: r), (x as? HTTPURLResponse)?.statusCode == 200, let h = Dia.leerTiempo(d) else { return guardadas }
        u.set(try? JSONEncoder().encode(h), forKey: clave); u.set(Date(), forKey: claveFecha)
        return h
    }

    static func leer() async -> DiaDatos {
        var d = DiaDatos()
        let store = EKEventStore(), cal = calendario
        let a = cal.startOfDay(for: Date()), b = cal.date(byAdding: .day, value: 3, to: a)!
        d.permisoCalendario = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        d.permisoRecordatorios = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
        if d.permisoCalendario {
            d.eventos = store.events(matching: store.predicateForEvents(withStart: a, end: b, calendars: nil))
                .filter { $0.status != .canceled }
                .map { DiaEvento(titulo: $0.title ?? "Evento", inicio: $0.startDate, fin: $0.endDate ?? $0.startDate, todoElDia: $0.isAllDay, calendario: $0.calendar?.title ?? "", lugar: $0.location ?? "", color: hex($0.calendar?.cgColor, "#7fb8ff")) }
        }
        if d.permisoRecordatorios {
            let p = store.predicateForIncompleteReminders(withDueDateStarting: a.addingTimeInterval(-1), ending: b, calendars: nil)
            d.recordatorios = await withCheckedContinuation { (c: CheckedContinuation<[DiaRecordatorio], Never>) in
                store.fetchReminders(matching: p) { rs in
                    c.resume(returning: (rs ?? []).compactMap { r in
                        guard let k = r.dueDateComponents, let v = cal.date(from: k) else { return nil }
                        return DiaRecordatorio(titulo: r.title ?? "Recordatorio", vence: v, conHora: k.hour != nil, color: hex(r.calendar?.cgColor, "#ffbe70"))
                    })
                }
            }
        }
        d.horas = await horas()
        return d
    }

    /// Shown in the widget gallery.
    static var ejemplo: DiaDatos {
        let cal = calendario, h = cal.startOfDay(for: Date())
        func a(_ x: Int, _ m: Int = 0) -> Date { cal.date(bySettingHour: x, minute: m, second: 0, of: h)! }
        return DiaDatos(eventos: [.init(titulo: "Trabajo", inicio: a(16), fin: a(20)), .init(titulo: "Pádel", inicio: a(21), fin: a(22, 30), color: "#7df0b0")],
                        recordatorios: [.init(titulo: "Comprar pan", vence: h, conHora: false)],
                        horas: (0..<24).map { DiaHora(t: h.addingTimeInterval(Double($0) * 3600), temp: 12 + 6 * sin(Double($0 - 8) / 24 * 2 * .pi), lluvia: 0, codigo: 1, esDia: (8...18).contains($0)) })
    }
}

struct DiaProveedor: TimelineProvider {
    func placeholder(in context: Context) -> DiaEntrada { DiaEntrada(date: Date(), datos: DiaFuente.ejemplo) }
    func getSnapshot(in context: Context, completion: @escaping (DiaEntrada) -> Void) {
        if context.isPreview { return completion(DiaEntrada(date: Date(), datos: DiaFuente.ejemplo)) }
        Task { completion(DiaEntrada(date: Date(), datos: await DiaFuente.leer())) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DiaEntrada>) -> Void) {
        Task {
            let d = await DiaFuente.leer(), ahora = Date()
            let xs = Dia.momentos(ahora, d, DiaFuente.calendario).map { DiaEntrada(date: $0, datos: d) }
            completion(Timeline(entries: xs, policy: .after(ahora.addingTimeInterval(30 * 60))))
        }
    }
}

// MARK: Pieces

private struct Tarjeta: ViewModifier {
    var fuerte = false
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(fuerte ? 0.17 : 0.09)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(fuerte ? 0.22 : 0.12), lineWidth: 0.7))
    }
}

private struct TiempoLinea: View {
    let t: DiaTiempo
    var extremos = true
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: t.simbolo).symbolRenderingMode(.multicolor).font(.system(size: 14))
            Text("\(t.temp)°").font(.system(size: 15, weight: .semibold, design: .rounded))
            if extremos { Text("\(t.max)° / \(t.min)°").font(.system(size: 13, design: .rounded)).foregroundStyle(hielo) }
        }
        .lineLimit(1).fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(t.temp) grados. Máxima \(t.max), mínima \(t.min)")
    }
}

private struct LluviaLinea: View {
    let texto: String
    var body: some View {
        Label(texto, systemImage: "umbrella.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(azul)
            .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TitularVista: View {
    let t: DiaTitular
    var grande: CGFloat = 32
    var lineas = 1
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: "briefcase.fill").font(.system(size: 11))
                Text(t.etiqueta).font(.system(size: 13, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(hielo)
            Text(t.grande).font(.system(size: grande, weight: .bold, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.5).widgetAccentable()
            Text(t.detalle).font(.system(size: 13)).foregroundStyle(hielo).lineLimit(lineas).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct FilaVista: View {
    let f: DiaFila
    var body: some View {
        HStack(spacing: 9) {
            if f.tipo == .evento { Capsule().fill(Color(hex: f.color)).frame(width: 3.5, height: 28).frame(width: 12) }
            else { Circle().strokeBorder(Color(hex: f.color), lineWidth: 1.8).frame(width: 12, height: 12) }
            VStack(alignment: .leading, spacing: 0) {
                Text(f.titulo).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(f.detalle).font(.system(size: 12)).foregroundStyle(hielo).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 34)
        .accessibilityElement(children: .combine)
        .accessibilityHint(f.tipo == .recordatorio ? "Recordatorio" : "")
    }
}

/// As many rows as fit, and how many are left out.
private struct Filas: View {
    let filas: [DiaFila]
    let datos: DiaDatos
    let maximo: Int

    private func lista(_ n: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(filas.prefix(n)) { f in Link(destination: hub("cal")) { FilaVista(f: f) } }
            if filas.count > n { Text("y \(filas.count - n) más").font(.system(size: 12, weight: .medium)).foregroundStyle(hielo).padding(.leading, 21) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        if !datos.permisoCalendario {
            Aviso(icono: "calendar.badge.exclamationmark", texto: "Abre Trabajo › Calendario en ATRIO y da permiso para ver tu agenda")
        } else if filas.isEmpty {
            Aviso(icono: "checkmark.circle", texto: "Nada más por hoy")
        } else {
            ViewThatFits(in: .vertical) {
                ForEach(Array((1...max(1, min(maximo, filas.count))).reversed()), id: \.self) { n in lista(n) }
            }
        }
    }
}

private struct Aviso: View {
    let icono: String, texto: String
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icono).font(.system(size: 17)).foregroundStyle(azul)
            Text(texto).font(.system(size: 13)).foregroundStyle(hielo).lineLimit(3).minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Sizes

struct DiaVista: View {
    let e: DiaEntrada
    @Environment(\.widgetFamily) private var familia

    private var cal: Calendar { DiaFuente.calendario }
    private var titular: DiaTitular { Dia.titular(e.date, e.datos, cal) }
    private var tiempo: DiaTiempo? { Dia.tiempo(e.date, e.datos, cal) }
    private var filas: [DiaFila] { Dia.filas(e.date, e.datos, cal) }
    private func fecha(_ f: Date.FormatStyle) -> String {
        let s = e.date.formatted(f.locale(Locale(identifier: "es_ES")))
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    var body: some View {
        switch familia {
        case .systemLarge: grande
        case .systemMedium: mediano
        case .accessoryRectangular: bloqueo
        case .accessoryInline: Text("Trabajo: " + titular.grande + (titular.corto == "mañana" ? " mañana" : ""))
        case .accessoryCircular: circulo
        default: pequeno
        }
    }

    private var pequeno: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(fecha(.dateTime.weekday(.abbreviated).day())).font(.system(size: 13, weight: .semibold)).foregroundStyle(hielo).lineLimit(1)
                Spacer(minLength: 2)
                if let t = tiempo { TiempoLinea(t: t, extremos: false) }
            }
            Spacer(minLength: 4)
            TitularVista(t: titular, grande: 25, lineas: 2)
            Spacer(minLength: 4)
            if let l = tiempo?.lluvia { LluviaLinea(texto: l) }
            else if let f = filas.first { Text(f.titulo).font(.system(size: 13, weight: .semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }

    private var mediano: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(fecha(.dateTime.weekday(.wide).day())).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Link(destination: hub("cal")) { TitularVista(t: titular, grande: 25, lineas: 2) }
                Spacer(minLength: 4)
                if let l = tiempo?.lluvia { LluviaLinea(texto: l) } else if let t = tiempo { TiempoLinea(t: t) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Filas(filas: filas, datos: e.datos, maximo: 3)
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .modifier(Tarjeta())
        }
    }

    private var grande: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(fecha(.dateTime.weekday(.wide).day().month(.wide))).font(.system(size: 17, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 6)
                if let t = tiempo { TiempoLinea(t: t) }
            }
            Link(destination: hub("cal")) {
                TitularVista(t: titular, grande: 36).padding(.horizontal, 14).padding(.vertical, 10).modifier(Tarjeta(fuerte: true))
            }
            if let l = tiempo?.lluvia { LluviaLinea(texto: l).padding(.horizontal, 4) }
            Filas(filas: filas, datos: e.datos, maximo: 6)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .modifier(Tarjeta())
        }
    }

    private var bloqueo: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(titular.etiqueta, systemImage: "briefcase.fill").font(.system(size: 13, weight: .medium)).lineLimit(1)
            Text(titular.grande).font(.system(size: 19, weight: .bold, design: .rounded).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6).widgetAccentable()
            Text(tiempo?.lluvia ?? filas.first.map { $0.titulo } ?? titular.detalle).font(.system(size: 13)).lineLimit(1).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The hour that matters now: when you finish if you are at work, else when you start.
    private var circulo: some View {
        let p = titular.grande.split(separator: "–").map(String.init)
        return ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: "briefcase.fill").font(.system(size: 11))
                Text(p.count == 2 ? (titular.activo ? p[1] : p[0]) : "Libre").font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                Text(titular.activo ? "sales" : titular.corto == "mañana" ? "mañana" : p.count == 2 ? "entras" : "hoy").font(.system(size: 9, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(titular.etiqueta + ", " + titular.grande)
    }
}

struct DiaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OrigenDia", provider: DiaProveedor()) { e in
            DiaVista(e: e)
                .foregroundStyle(.white)
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Color(red: 38/255, green: 74/255, blue: 158/255), Color(red: 20/255, green: 38/255, blue: 92/255), Color(red: 12/255, green: 20/255, blue: 48/255)], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .widgetURL(hub("hoy"))
        }
        .configurationDisplayName("Mi día")
        .description("A qué hora trabajas, el tiempo y lo que te queda de hoy.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline, .accessoryCircular])
    }
}
