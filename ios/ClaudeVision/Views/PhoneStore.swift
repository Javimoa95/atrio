import Foundation
import Network
import UIKit

// Habits, notes, pádel and Latas live here, on the iPhone. The pages read and change them through this store (with the
// PC on or off); every change is written to disk before the screen says it is saved, and goes to the PC when it answers.

@MainActor
final class PhoneStore {
    static let shared = PhoneStore()
    private var boxes: [String: PhoneBox] = [:]
    private var broken: Set<String> = []       // on disk but unreadable right now: never written over
    private var flying: Set<String> = []
    private var syncing = false, again = false, booted = false, off = false
    private var soon: Task<Void, Never>?
    private let path = NWPathMonitor()
    private let root: URL

    private init() {
        root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Telefono", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    }
    func boot() {
        guard !booted else { return }; booted = true
        path.pathUpdateHandler = { @Sendable p in if p.status == .satisfied { Task { @MainActor in await PhoneStore.shared.sync() } } }
        path.start(queue: DispatchQueue(label: "origen.phone.net"))
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in Task { @MainActor in await PhoneStore.shared.sync() } }
    }
    var hasPending: Bool { PhoneRule.sets.contains { !(box($0)?.ops.isEmpty ?? true) } }

    // MARK: disk

    private func file(_ set: String) -> URL { root.appendingPathComponent(set + ".json") }
    /// nil when the file is there but can't be read (iPhone not unlocked since it started, or damaged).
    private func box(_ set: String) -> PhoneBox? {
        if let b = boxes[set] { return b }
        let u = file(set)
        guard FileManager.default.fileExists(atPath: u.path) else { boxes[set] = PhoneBox(); return boxes[set] }
        guard let d = try? Data(contentsOf: u) else { return nil }
        guard let b = try? JSONDecoder().decode(PhoneBox.self, from: d) else {
            // damaged: put it aside, whole, and start again from the PC's copy
            guard !broken.contains(set) else { return nil }
            let aside = root.appendingPathComponent("\(set).roto-\(Int(Date().timeIntervalSince1970)).json")
            do { try FileManager.default.moveItem(at: u, to: aside) } catch { broken.insert(set); return nil }
            NSLog("%@", "[Phone] \(set).json could not be read; kept as \(aside.lastPathComponent)")
            boxes[set] = PhoneBox(); return boxes[set]
        }
        boxes[set] = b; return b
    }
    private func write(_ set: String, _ b: PhoneBox) -> Bool {
        guard let d = try? JSONEncoder().encode(b), (try? d.write(to: file(set), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return false }
        boxes[set] = b; return true
    }

    // MARK: messages from the pages

    func handle(_ m: [String: Any]) async -> [String: Any] {
        let set = m["set"] as? String ?? ""
        switch m["op"] as? String {
        case "load":
            guard PhoneRule.sets.contains(set), let b = box(set), let s = b.state else { if m["set"] != nil { Task { await sync() } }; return ["ok": false] }
            return ["ok": true, "state": s, "at": b.at, "off": off, "ops": b.ops.map { ["id": $0.id, "at": $0.at, "path": $0.path, "body": $0.body] as [String: Any] }]
        case "add":
            guard PhoneRule.sets.contains(set), var b = box(set), b.state != nil, let id = m["id"] as? String, PhoneRule.validId(id), let p = m["path"] as? String, PhoneRule.validPath(set, p),
                  let body = m["body"] as? String, body.utf8.count < 200_000 else { return ["ok": false] }
            b.add(PhoneOp(id: id, at: (m["at"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970 * 1000, path: p, body: body, merge: m["merge"] as? String ?? ""), flying: flying)
            guard write(set, b) else { return ["ok": false] }
            soon?.cancel(); soon = Task { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { await sync() } }   // several taps in a row travel together
            return ["ok": true]
        case "sync":
            await sync(); return ["ok": !off, "off": off, "left": PhoneRule.sets.reduce(0) { $0 + (box($1)?.ops.count ?? 0) }]
        default: return ["ok": false]
        }
    }

    // MARK: the PC

    private struct Reply: Decodable { let sets: [String: PhoneAnswer] }
    /// Sends the waiting changes and takes what is new on the PC. Safe to call at any time.
    func sync() async {
        if syncing { again = true; while syncing { try? await Task.sleep(for: .milliseconds(100)) }; return }
        syncing = true
        let app = UIApplication.shared; var bg = UIBackgroundTaskIdentifier.invalid
        bg = app.beginBackgroundTask(withName: "telefono") { MainActor.assumeIsolated { app.endBackgroundTask(bg); bg = .invalid } }
        defer { syncing = false; if bg != .invalid { app.endBackgroundTask(bg) } }
        let was = off; var changed: Set<String> = [], rounds = 0
        repeat { again = false; rounds += 1; guard await round(&changed) else { break } } while rounds < 10 && (again || PhoneRule.sets.contains { (box($0)?.ops.count ?? 0) > 0 && !stuck.contains($0) })
        if !changed.isEmpty || was != off { push(changed) }
        if changed.contains("latas") { Task { await LataStore.shared.sync() } }   // the widget's numbers
    }
    private var stuck: Set<String> = []        // the PC can't take these right now (JARVIS off, for notes)

    private func round(_ changed: inout Set<String>) async -> Bool {
        let cfg = ClaudeConfig.load()
        guard !cfg.channelToken.isEmpty, let u = URL(string: cfg.baseURL.absoluteString + "/app/local/sync") else { return false }
        var sets: [String: Any] = [:], sent: Set<String> = []; stuck = []
        for s in PhoneRule.sets { if let b = box(s) {
            let ops = b.ops.prefix(100); ops.forEach { sent.insert($0.id) }
            sets[s] = ["hash": b.hash, "ops": ops.map { ["id": $0.id, "at": $0.at, "path": $0.path, "body": $0.body] as [String: Any] }]
        } }
        guard let body = try? JSONSerialization.data(withJSONObject: ["v": 1, "sets": sets]) else { return false }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 28)
        r.httpMethod = "POST"; r.httpBody = body
        r.setValue("Bearer \(cfg.channelToken)", forHTTPHeaderField: "Authorization"); r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        flying = sent; defer { flying = [] }
        guard let (d, resp) = try? await URLSession.shared.data(for: r), let code = (resp as? HTTPURLResponse)?.statusCode else { off = true; return false }
        guard code == 200, let a = try? JSONDecoder().decode(Reply.self, from: d) else { off = code >= 500 || code == 200; return false }
        off = false
        for (s, x) in a.sets where PhoneRule.sets.contains(s) {
            guard let old = box(s) else { continue }; var b = old
            if x.later != nil { stuck.insert(s) }
            if let n = x.state, old.shrinks(to: n), let keep = try? JSONEncoder().encode(old) { try? keep.write(to: root.appendingPathComponent(s + ".antes.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
            let c = b.take(x, now: Date().timeIntervalSince1970 * 1000)
            if b.ops.count == old.ops.count && !old.ops.isEmpty { stuck.insert(s) }   // nothing moved: don't insist now
            guard b != old else { continue }
            if write(s, b) { if c { changed.insert(s) } } else { stuck.insert(s) }
        }
        return true
    }
    /// Tells the open page that something changed, or that the PC came or went.
    private func push(_ sets: Set<String>) {
        guard let d = try? JSONSerialization.data(withJSONObject: ["sets": Array(sets), "off": off] as [String: Any]), let js = String(data: d, encoding: .utf8) else { return }
        HubWeb.current?.web?.evaluateJavaScript("window.onStore&&window.onStore(\(js))")
    }
}
