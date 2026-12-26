import Foundation

// Ocio › Latas: what the app and the small widget share, and the rules that need no screen (tested on their own).

/// The month in numbers, as the PC worked it out, plus the cans still waiting on the phone.
struct LataResumen: Codable, Equatable {
    var month = "", n = 0, spent = 0.0, est = false, free = 0, fav = "", favN = 0, record = 0
    var pending = 0          // taken this month and not on the PC yet
    var pendingMonth = ""

    /// What to show at `date`: a new month starts from zero even if the app has not been opened.
    func at(_ date: Date) -> LataResumen {
        let k = LataRegla.month(date); var r = self
        if month != k { r = LataResumen(); r.month = k; r.record = max(record, n); r.pending = pending; r.pendingMonth = pendingMonth }
        if r.pendingMonth != k { r.pending = 0 }
        return r
    }
    var total: Int { n + pending }
    /// How full the can is: full means matching the best month (at least 10, so the first cans don't fill it at once).
    var level: Double { min(1, Double(total) / Double(max(10, record))) }
    var money: String { (est ? "≈ " : "") + LataRegla.euros(spent) }
}

struct LataFoto: Codable, Identifiable, Equatable {
    let id: String
    var at: Double           // ms
    var free = false
    var price: Double?
    var code: String?
    var tries = 0
    var error: String?
}

enum LataRegla {
    private static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Madrid") ?? .current; return c }
    static func month(_ d: Date) -> String { let c = cal.dateComponents([.year, .month], from: d); return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0) }
    static func euros(_ v: Double) -> String { String(format: "%.2f", v).replacingOccurrences(of: ".", with: ",") + " €" }
    /// "1,95", "1.95 €" → 1.95. Nothing, letters, zero or more than 50 € → nil.
    static func price(_ s: String) -> Double? {
        let t = s.replacingOccurrences(of: "€", with: "").replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard t.range(of: "^[0-9]{1,2}(\\.[0-9]{0,2})?$", options: .regularExpression) != nil, let v = Double(t), v >= 0.01, v <= 50 else { return nil }
        return v
    }
    static func validId(_ s: String) -> Bool { s.range(of: "^[a-f0-9-]{8,40}$", options: .regularExpression) != nil }
    static func validCode(_ s: String) -> Bool { s.range(of: "^[0-9]{8,14}$", options: .regularExpression) != nil }

    struct Aviso: Equatable { let id: String, title: String, body: String, link: String, when: DateComponents }
    private static let names = ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"]
    /// The month's recap is announced on the 1st at 11:00, the year's on 1 January at 12:00.
    static func recaps(_ now: Date) -> [Aviso] {
        let c = cal.dateComponents([.year, .month], from: now); guard let y = c.year, let m = c.month else { return [] }
        var w = DateComponents(); w.year = m == 12 ? y + 1 : y; w.month = m == 12 ? 1 : m + 1; w.day = 1; w.hour = 11; w.minute = 0
        var a = DateComponents(); a.year = y + 1; a.month = 1; a.day = 1; a.hour = 12; a.minute = 0
        let k = String(format: "%04d-%02d", y, m)
        return [Aviso(id: "latas-" + k, title: "Tu \(names[m - 1]) en latas", body: "Mira cuántas fueron, cuánto te costaron y cuál ganó.", link: "origen://hub/ocio/latas/" + k, when: w),
                Aviso(id: "latas-\(y)", title: "Tu \(y) en latas", body: "El resumen del año ya está listo.", link: "origen://hub/ocio/latas/\(y)", when: a)]
    }
}

/// The folder that the app and its widget share. When the app is signed at home its names get a prefix, so it is read from the app's own name.
enum LataGrupo {
    static func id(bundle: String) -> String {
        let first = bundle.split(separator: ".").first.map(String.init) ?? ""
        return "group." + (first.hasPrefix("XTL-") ? first + "." : "") + "com.claudevision.app"
    }
    private static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id(bundle: Bundle.main.bundleIdentifier ?? ""))?.appendingPathComponent("latas.json")
    }
    static func read() -> LataResumen? { file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(LataResumen.self, from: $0) } }
    @discardableResult static func write(_ r: LataResumen) -> Bool {
        guard let f = file, let d = try? JSONEncoder().encode(r) else { return false }
        return (try? d.write(to: f, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
    }
}
