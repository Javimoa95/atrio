import CryptoKit
import Foundation

/// The last good copy of the four hub pages and the data they showed, so ATRIO still opens without internet or with
/// the PC off. Lives in Application Support, encrypted by iOS and readable only while the iPhone is unlocked, and is
/// left out of iCloud backups. A copy belongs to one PC + key: linking the app to another one throws the old copy away.
enum HubSnap {
    private struct Entry: Codable { let key: String; let type: String; let body: String }
    private static let queue = DispatchQueue(label: "origen.snap", qos: .utility)
    private static let maxBody = 3_000_000, maxTotal = 60_000_000, maxAge: TimeInterval = 30 * 86_400
    /// Never stored, whatever a page asks for: remote control, live screen, file contents, logs, and anything with a key in it.
    private static let never = ["/ctl", "/files/get", "/sys/screen", "/logs", "/jf/", "/bank/coach", "/up/"]

    private static func hash(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

    private static func folder() -> URL? {
        let cfg = ClaudeConfig.load(), fm = FileManager.default
        guard !cfg.channelToken.isEmpty, let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        var root = base.appendingPathComponent("HubSnap", isDirectory: true)
        let mine = String(hash(cfg.baseURL.absoluteString + "|" + cfg.channelToken).prefix(24)), dir = root.appendingPathComponent(mine, isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            for old in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: old) }
            do { try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete]) } catch { return nil }
            var v = URLResourceValues(); v.isExcludedFromBackup = true; try? root.setResourceValues(v)
        }
        return dir
    }
    private static func file(_ key: String) -> URL? { folder()?.appendingPathComponent(hash(key) + ".json") }
    private static func date(_ u: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
    private static func allowed(_ key: String) -> Bool {
        key.hasPrefix("/") && key.count < 600 && !key.contains("token=") && !never.contains { key.hasPrefix($0) }
    }
    private static func write(_ key: String, _ type: String, _ body: String) -> Bool {
        guard body.utf8.count <= maxBody, let u = file(key), let d = try? JSONEncoder().encode(Entry(key: key, type: type, body: body)) else { return false }
        return (try? d.write(to: u, options: [.atomic, .completeFileProtection])) != nil
    }
    private static func read(_ key: String) -> (Entry, Date)? {
        guard let u = file(key), let at = date(u), Date().timeIntervalSince(at) < maxAge,
              let d = try? Data(contentsOf: u), let e = try? JSONDecoder().decode(Entry.self, from: d), e.key == key else { return nil }
        return (e, at)
    }

    // MARK: pages
    static func savePage(_ hub: String, _ html: Data) {
        guard let s = String(data: html, encoding: .utf8), s.contains("</html>") else { return }
        queue.async { _ = write("page:" + hub, "text/html", s) }
    }
    static func hasPage(_ hub: String) -> Bool { bundled(hub) != nil || queue.sync { read("page:" + hub) != nil } }
    /// The page that came inside the app.
    private static func bundled(_ hub: String) -> String? { Bundle.main.url(forResource: "hub-" + hub, withExtension: "html").flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
    /// The newer of the page last fetched from the PC and the one inside the app. `copy`: the PC didn't answer (the page then
    /// shows its "Sin conexión" bar straight away).
    static func best(_ hub: String, copy: Bool = false) -> Data? {
        let own = bundled(hub)
        return queue.sync {
            let kept = read("page:" + hub)
            let at = kept?.1 ?? .now
            var html = own ?? kept?.0.body
            if let k = kept?.0.body, let o = own, PhoneRule.stamp(k) >= PhoneRule.stamp(o) { html = k }
            guard let html, let r = html.range(of: "<head>") else { return nil }
            guard copy else { return Data(html.utf8) }
            let mark = "<script>(window.ATRIO=window.ATRIO||{}).saved={at:\(Int(at.timeIntervalSince1970 * 1000))}</script>"
            return Data(html.replacingCharacters(in: r, with: "<head>" + mark).utf8)
        }
    }
    static func pageAge(_ hub: String) -> TimeInterval { queue.sync { file("page:" + hub).flatMap(date).map { Date().timeIntervalSince($0) } ?? .infinity } }

    // MARK: data (messages from the pages)
    static func handle(_ m: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        let op = m["op"] as? String ?? "", key = m["key"] as? String ?? "", body = m["body"] as? String, type = m["ct"] as? String ?? "application/json"
        queue.async {
            var out: [String: Any] = ["ok": false]
            if op == "clear" {   // something was removed: forget every copy that could still show it
                if key.count > 1, key.hasPrefix("/"), let dir = folder() {
                    for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                        if let d = try? Data(contentsOf: u), let e = try? JSONDecoder().decode(Entry.self, from: d), e.key.hasPrefix(key) { try? FileManager.default.removeItem(at: u) }
                    }
                    out["ok"] = true
                }
            } else if allowed(key) {
                switch op {
                case "put": if let body { out["ok"] = write(key, type, body) }
                case "touch":   // same data as last time: only the time changes
                    if let u = file(key), FileManager.default.fileExists(atPath: u.path) { out["ok"] = (try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: u.path)) != nil }
                case "get":
                    if let (e, at) = read(key) { out = ["ok": true, "body": e.body, "ct": e.type, "at": Int(at.timeIntervalSince1970 * 1000)] }
                    else if key == "/uiasset/leaflet.js" || key == "/uiasset/leaflet.css", let u = Bundle.main.url(forResource: "leaflet", withExtension: String(key.split(separator: ".").last ?? "")), let s = try? String(contentsOf: u, encoding: .utf8) {   // the map library travels inside the app
                        out = ["ok": true, "body": s, "ct": key.hasSuffix("css") ? "text/css" : "text/javascript", "at": Int(Date().timeIntervalSince1970 * 1000)]
                    }
                default: break
                }
            }
            DispatchQueue.main.async { reply(out) }
        }
    }

    /// Drops copies older than a month, then the oldest ones above the size limit.
    static func prune() {
        queue.async {
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            guard let dir = folder(), let all = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
            var total = 0
            let items = all.map { u -> (URL, Date, Int) in let v = try? u.resourceValues(forKeys: Set(keys)); return (u, v?.contentModificationDate ?? .distantPast, v?.fileSize ?? 0) }.sorted { $0.1 > $1.1 }
            for (u, at, size) in items { total += size; if total > maxTotal || Date().timeIntervalSince(at) > maxAge { try? FileManager.default.removeItem(at: u) } }
        }
    }
}
