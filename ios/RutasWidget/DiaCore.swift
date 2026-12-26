import Foundation

// Rules of the "Mi día" widget: no iOS frameworks here, so they can be tested on the PC.
// Work hours follow the same rule as JARVIS (lib/horario.mjs): an event in the «Trabajo» calendar, or whose title starts
// with «trabajo», sets the hours of that day. With none: Monday to Friday, 16:00 to 20:00.

struct DiaEvento: Equatable {
    var titulo: String
    var inicio: Date
    var fin: Date
    var todoElDia = false
    var calendario = ""
    var lugar = ""
    var color = "#7fb8ff"
}
struct DiaRecordatorio: Equatable { var titulo: String; var vence: Date; var conHora: Bool; var color = "#ffb45e" }
struct DiaHora: Codable, Equatable { var t: Date; var temp: Double; var lluvia: Int; var codigo: Int; var esDia: Bool }

struct DiaDatos: Equatable {
    var eventos: [DiaEvento] = []
    var recordatorios: [DiaRecordatorio] = []
    var horas: [DiaHora] = []
    var permisoCalendario = true
    var permisoRecordatorios = true
}

struct Jornada: Equatable {
    enum Origen { case calendario, habitual, libre }
    var origen: Origen
    var turnos: [DateInterval] = []
    /// Title of an all-day work event: it says something about the day, but not the hours.
    var aviso: String?
    var festivo = false
}

struct DiaTitular: Equatable { var etiqueta: String; var grande: String; var detalle: String; var corto: String; var activo: Bool }
struct DiaFila: Equatable, Identifiable {
    enum Tipo { case evento, recordatorio }
    var id: String; var tipo: Tipo; var titulo: String; var detalle: String; var color: String
}
struct DiaTiempo: Equatable { var temp: Int; var max: Int; var min: Int; var simbolo: String; var lluvia: String? }

enum Dia {
    static let entradaHabitual = (16, 0), salidaHabitual = (20, 0)
    static let lluviaDesde = 50

    static func plano(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es_ES")).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func esTrabajo(_ e: DiaEvento) -> Bool {
        if plano(e.calendario) == "trabajo" { return true }
        let t = plano(e.titulo)
        guard t.hasPrefix("trabajo") else { return false }
        return t.dropFirst(7).first.map { !($0.isLetter || $0.isNumber || $0 == "_") } ?? true
    }
    static func esFestivo(_ e: DiaEvento) -> Bool {
        let c = plano(e.calendario)
        return e.todoElDia && (c.contains("festiv") || c.contains("holiday"))
    }
    static func toca(_ e: DiaEvento, _ dia: Date, _ cal: Calendar) -> Bool {
        let a = cal.startOfDay(for: dia), b = cal.date(byAdding: .day, value: 1, to: a)!
        return e.inicio < b && (e.fin > e.inicio ? e.fin > a : e.inicio >= a)
    }

    static func jornada(_ dia: Date, _ evs: [DiaEvento], _ cal: Calendar) -> Jornada {
        let hoy = evs.filter { toca($0, dia, cal) }
        let trabajo = hoy.filter(esTrabajo)
        let festivo = hoy.contains(where: esFestivo)
        let turnos = trabajo.filter { !$0.todoElDia }.map { DateInterval(start: $0.inicio, end: max($0.inicio, $0.fin)) }.sorted { $0.start < $1.start }
        let aviso = trabajo.first { $0.todoElDia }?.titulo
        if !turnos.isEmpty { return Jornada(origen: .calendario, turnos: turnos, aviso: aviso, festivo: festivo) }
        if let aviso { return Jornada(origen: .calendario, aviso: aviso, festivo: festivo) }
        if cal.isDateInWeekend(dia) { return Jornada(origen: .libre, festivo: festivo) }
        let a = cal.date(bySettingHour: entradaHabitual.0, minute: entradaHabitual.1, second: 0, of: dia)!
        let b = cal.date(bySettingHour: salidaHabitual.0, minute: salidaHabitual.1, second: 0, of: dia)!
        return Jornada(origen: .habitual, turnos: [DateInterval(start: a, end: b)], festivo: festivo)
    }

    static func hora(_ d: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
    static func tramo(_ i: DateInterval, _ cal: Calendar) -> String { hora(i.start, cal) + (i.duration > 0 ? "–" + hora(i.end, cal) : "") }
    static func dentroDe(_ s: TimeInterval) -> String {
        let m = max(1, Int((s / 60).rounded(.up)))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60)"
    }

    /// How sure the hours are. Empty when they come from the calendar.
    private static func matiz(_ j: Jornada, permiso: Bool) -> String {
        guard j.origen == .habitual else { return "" }
        if !permiso { return "sin ver tu calendario" }
        return j.festivo ? "es festivo, confírmalo" : "horario habitual"
    }
    private static func unir(_ xs: String...) -> String { xs.filter { !$0.isEmpty }.joined(separator: " · ") }

    static func titular(_ ahora: Date, _ d: DiaDatos, _ cal: Calendar) -> DiaTitular {
        let hoy = jornada(ahora, d.eventos, cal)
        let sig = jornada(cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: ahora))!, d.eventos, cal)
        let m = matiz(hoy, permiso: d.permisoCalendario)
        if let i = hoy.turnos.firstIndex(where: { $0.end > ahora }) {
            let t = hoy.turnos[i], dentro = t.start <= ahora
            let luego = i + 1 < hoy.turnos.count ? "luego " + tramo(hoy.turnos[i + 1], cal) : ""
            let cuenta = (dentro ? "sales en " : "entras en ") + dentroDe((dentro ? t.end : t.start).timeIntervalSince(ahora))
            return DiaTitular(etiqueta: dentro ? "Trabajando" : "Trabajas hoy", grande: tramo(t, cal), detalle: unir(cuenta, luego, m), corto: cuenta, activo: dentro)
        }
        if hoy.turnos.isEmpty, let a = hoy.aviso { return DiaTitular(etiqueta: "Trabajo hoy", grande: a, detalle: "sin horas en el calendario", corto: "sin horas", activo: false) }
        // Finished, or a day off: what matters now is tomorrow.
        let previo = hoy.turnos.isEmpty ? "Hoy libre" : "Por hoy has terminado"
        if let t = sig.turnos.first {
            let mas = sig.turnos.count > 1 ? "y " + tramo(sig.turnos[1], cal) : ""
            return DiaTitular(etiqueta: "Mañana trabajas", grande: tramo(t, cal), detalle: unir(previo, mas, matiz(sig, permiso: d.permisoCalendario)), corto: "mañana", activo: false)
        }
        if let a = sig.aviso { return DiaTitular(etiqueta: "Trabajo mañana", grande: a, detalle: "sin horas en el calendario", corto: "mañana", activo: false) }
        return DiaTitular(etiqueta: "Trabajo", grande: hoy.turnos.isEmpty ? "Hoy libre" : "Mañana libre", detalle: hoy.turnos.isEmpty ? "mañana también" : previo, corto: hoy.turnos.isEmpty ? "hoy" : "mañana", activo: false)
    }

    /// What is left of today, by time; things without a time go last; then tomorrow's.
    static func filas(_ ahora: Date, _ d: DiaDatos, _ cal: Calendar) -> [DiaFila] {
        let manana = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: ahora))!
        let otros = d.eventos.filter { !esTrabajo($0) }
        var hoy: [(Date, DiaFila)] = []
        func detalle(_ e: DiaEvento, _ dia: Date) -> String {
            let h: String
            if e.todoElDia { h = "Todo el día" }
            else if e.inicio <= ahora { h = "Ahora, hasta las " + hora(e.fin, cal) }
            else { h = tramo(DateInterval(start: e.inicio, end: max(e.inicio, e.fin)), cal) }
            return e.lugar.isEmpty ? h : h + " · " + e.lugar.split(whereSeparator: \.isNewline).first.map(String.init)!
        }
        for e in otros where toca(e, ahora, cal) && (e.todoElDia || max(e.fin, e.inicio) > ahora) {
            hoy.append((e.todoElDia ? manana.addingTimeInterval(-1) : max(e.inicio, ahora.addingTimeInterval(-1)), DiaFila(id: "e\(e.inicio.timeIntervalSince1970)\(e.titulo)", tipo: .evento, titulo: e.titulo, detalle: detalle(e, ahora), color: e.color)))
        }
        for r in d.recordatorios where cal.isDate(r.vence, inSameDayAs: ahora) {
            let tarde = r.conHora && r.vence < ahora
            hoy.append((r.conHora ? r.vence : manana.addingTimeInterval(-2), DiaFila(id: "r\(r.vence.timeIntervalSince1970)\(r.titulo)", tipo: .recordatorio, titulo: r.titulo,
                                                                                         detalle: !r.conHora ? "Hoy" : tarde ? "Era a las " + hora(r.vence, cal) : "A las " + hora(r.vence, cal), color: r.color)))
        }
        let x = hoy.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1)
        let y = otros.filter { toca($0, manana, cal) && $0.inicio >= manana }.sorted { ($0.todoElDia ? 1 : 0, $0.inicio) < ($1.todoElDia ? 1 : 0, $1.inicio) }
            .map { DiaFila(id: "m\($0.inicio.timeIntervalSince1970)\($0.titulo)", tipo: .evento, titulo: $0.titulo, detalle: "Mañana · " + detalle($0, manana), color: $0.color) }
        return x + y
    }

    static func tiempo(_ ahora: Date, _ d: DiaDatos, _ cal: Calendar) -> DiaTiempo? {
        guard let h = d.horas.last(where: { $0.t <= ahora }), ahora.timeIntervalSince(h.t) < 3600 else { return nil }
        let hoy = d.horas.filter { cal.isDate($0.t, inSameDayAs: ahora) }.map(\.temp)
        var lluvia: String?
        if h.lluvia >= lluviaDesde { lluvia = "Lluvia probable ahora · \(h.lluvia) %" }
        else if let l = d.horas.first(where: { $0.t > ahora && cal.isDate($0.t, inSameDayAs: ahora) && $0.lluvia >= lluviaDesde }) { lluvia = "Lluvia sobre las \(hora(l.t, cal)) · \(l.lluvia) %" }
        return DiaTiempo(temp: Int(h.temp.rounded()), max: Int((hoy.max() ?? h.temp).rounded()), min: Int((hoy.min() ?? h.temp).rounded()), simbolo: simbolo(h.codigo, h.esDia), lluvia: lluvia)
    }
    static func simbolo(_ c: Int, _ dia: Bool) -> String {
        switch c {
        case 0, 1: return dia ? "sun.max.fill" : "moon.stars.fill"
        case 2: return dia ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    /// Open-Meteo, asked with timeformat=unixtime.
    static func leerTiempo(_ data: Data) -> [DiaHora]? {
        struct R: Decodable { struct H: Decodable { let time: [Double]; let temperature_2m: [Double?]; let precipitation_probability: [Int?]; let weather_code: [Int?]; let is_day: [Int?] }; let hourly: H }
        guard let h = try? JSONDecoder().decode(R.self, from: data).hourly else { return nil }
        let n = [h.time.count, h.temperature_2m.count, h.precipitation_probability.count, h.weather_code.count, h.is_day.count].min() ?? 0
        let xs = (0..<n).compactMap { i in h.temperature_2m[i].map { DiaHora(t: Date(timeIntervalSince1970: h.time[i]), temp: $0, lluvia: h.precipitation_probability[i] ?? 0, codigo: h.weather_code[i] ?? 3, esDia: h.is_day[i] != 0) } }
        return xs.isEmpty ? nil : xs
    }

    /// When the picture changes: every 5 minutes for 2 hours, then every 15, then hourly, plus the exact start and end of things.
    static func momentos(_ ahora: Date, _ d: DiaDatos, _ cal: Calendar) -> [Date] {
        var r: Set<Date> = [ahora]
        let cinco = Date(timeIntervalSince1970: (ahora.timeIntervalSince1970 / 300).rounded(.down) * 300)
        for i in 1...24 { r.insert(cinco.addingTimeInterval(Double(i) * 300)) }
        for i in 1...16 { r.insert(cinco.addingTimeInterval(7200 + Double(i) * 900)) }
        for i in 1...20 { r.insert(cinco.addingTimeInterval(21600 + Double(i) * 3600)) }
        let tope = ahora.addingTimeInterval(26 * 3600)
        let hitos = d.eventos.filter { !$0.todoElDia }.flatMap { [$0.inicio, $0.fin] } + [cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: ahora))!]
            + jornada(ahora, d.eventos, cal).turnos.flatMap { [$0.start, $0.end] }
        for h in hitos where h > ahora && h < tope { r.insert(h) }
        return Array(r.sorted().prefix(80))
    }
}
