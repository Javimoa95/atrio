import Foundation

// ATRIO's own data on the iPhone: the rules that need no screen and no network (tested on their own).

/// One change made on this phone. `body` is JSON text; the pages write it and the PC reads it.
struct PhoneOp: Codable, Equatable {
    let id: String
    let at: Double          // ms
    let path: String
    let body: String
    let merge: String       // a later change with the same mark replaces this one while it hasn't been sent (a note being typed)
}
struct PhoneBad: Codable, Equatable { let op: PhoneOp, error: String, at: Double }

/// What the PC answers for one kind of data.
struct PhoneAnswer: Decodable {
    struct Bad: Decodable { let id: String, error: String }
    var done: [String]?, bad: [Bad]?, hash: String?, state: String?, later: String?
}

/// One kind of data (habits, notes, pádel, Latas): the last state the PC gave, and the changes it doesn't have yet.
struct PhoneBox: Codable, Equatable {
    var hash = "", state: String?, at = 0.0
    var ops: [PhoneOp] = [], bad: [PhoneBad] = []

    /// `flying`: changes already on their way to the PC, which can't be replaced any more.
    mutating func add(_ o: PhoneOp, flying: Set<String>) {
        guard !ops.contains(where: { $0.id == o.id }) else { return }
        if !o.merge.isEmpty { ops.removeAll { $0.merge == o.merge && !flying.contains($0.id) } }
        ops.append(o)
    }
    /// Takes the PC's answer. True when what the user sees may have changed.
    mutating func take(_ a: PhoneAnswer, now: Double) -> Bool {
        let done = Set(a.done ?? []), bad = Dictionary((a.bad ?? []).map { ($0.id, $0.error) }, uniquingKeysWith: { x, _ in x })
        let settled = !done.isEmpty || !bad.isEmpty
        // without the new state the settled changes must stay: they are what the screen is showing
        if settled && a.state == nil && a.hash != hash { return false }
        for o in ops { if let e = bad[o.id] { self.bad.append(PhoneBad(op: o, error: e, at: now)) } }
        if self.bad.count > 50 { self.bad.removeFirst(self.bad.count - 50) }
        ops.removeAll { done.contains($0.id) || bad[$0.id] != nil }
        if a.hash != nil { at = now }
        guard let s = a.state, let h = a.hash else { return settled }
        state = s; hash = h
        return true
    }
    /// A state that lost more than half: the old one is worth keeping aside.
    func shrinks(to s: String) -> Bool { (state?.utf8.count ?? 0) > 2000 && s.utf8.count * 2 < (state?.utf8.count ?? 0) }
}

enum PhoneRule {
    static let sets = ["life", "notes", "padel", "latas"]
    static func validPath(_ set: String, _ p: String) -> Bool { p.hasPrefix("/" + set + "/") && p.range(of: "^/[a-z]+/[a-z]+$", options: .regularExpression) != nil }
    static func validId(_ s: String) -> Bool { s.range(of: "^[A-Za-z0-9_-]{8,64}$", options: .regularExpression) != nil }
    /// The date stamp of a page (<meta name="origen-v" content="202612261130">); 0 when it has none.
    static func stamp(_ html: String) -> Int {
        guard let r = html.range(of: "<meta name=\"origen-v\" content=\"") else { return 0 }
        return Int(html[r.upperBound...].prefix { $0.isNumber }) ?? 0
    }
}
