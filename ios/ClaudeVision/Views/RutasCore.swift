import SwiftUI
import CoreLocation
import CoreMotion
import AVFoundation
import UserNotifications

// MARK: - Rutas: car + motorbike ride tracker. The PC hub is the master copy (see hub/RUTAS-API.md).

// MARK: Formatting

func rFmtDur(_ s: Double) -> String {
    let t = Int(max(0, s.rounded()))
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}
func rFmtKm(_ m: Double, unit: Bool = true) -> String {
    let km = m / 1000
    let s = (km >= 100 ? String(format: "%.0f", km) : String(format: "%.1f", km)).replacingOccurrences(of: ".", with: ",")
    return unit ? s + " km" : s
}
func rFmtSpd(_ mps: Double, unit: Bool = true) -> String { "\(Int((mps * 3.6).rounded()))" + (unit ? " km/h" : "") }
func rFmtDelta(_ s: Double) -> String { (s >= 0 ? "+" : "−") + rFmtDur(abs(s)) }
func rModeIcon(_ mode: String) -> String {
    if mode == "car" { return "car.fill" }
    return UIImage(systemName: "motorcycle") != nil ? "motorcycle" : "bicycle"
}
func rModeName(_ mode: String) -> String { mode == "car" ? "Coche" : "Moto" }

/// Great-circle distance in metres.
func rDist(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
}

// MARK: API (through VisionClaude's /app/* proxy, per-phone token; 401 → unlink)

enum RutasAPI {
    static func data(_ path: String, body: Any? = nil, timeout: TimeInterval = 30) async throws -> Data {
        let c = ClaudeConfig.load()
        guard !c.channelToken.isEmpty else { throw HubError.msg("Vincula la app con tu PC.") }
        let base = c.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/app" + path) else { throw HubError.msg("Dirección mal formada") }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("Bearer \(c.channelToken)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (d, r) = try await URLSession.shared.data(for: req)
        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { Unlink.trigger(); throw HubError.msg("Desvinculado desde el PC") }
        if code == 404 { throw HubError.msg("El PC aún no tiene Rutas activado. Reinicia VisionClaude en el PC.") }
        if code == 502 { throw HubError.msg("El hub del PC no responde. ¿Está encendido?") }
        guard (200..<300).contains(code) else { throw HubError.msg("Error \(code)") }
        return d
    }
    static func call(_ path: String, body: Any? = nil, timeout: TimeInterval = 30) async throws -> JSON {
        let j = try JSONDecoder().decode(JSON.self, from: try await data(path, body: body, timeout: timeout))
        if let e = j["error"].string { throw HubError.msg(e) }
        if let e = j["off"].string { throw HubError.msg(e) }
        return j
    }
    static func esc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?&="))) ?? s }
}

// MARK: Phone-side cache: the last ~20 rides, fetched again on demand. Lives in Caches (wiped on unlink).

enum RideCache {
    static var dir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("RutasCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func get(_ key: String) -> JSON? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(key + ".json")) else { return nil }
        return try? JSONDecoder().decode(JSON.self, from: d)
    }
    static func put(_ key: String, _ data: Data) {
        try? data.write(to: dir.appendingPathComponent(key + ".json"), options: .atomic)
        prune()
    }
    static func remove(_ key: String) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(key + ".json")) }
    /// Keep only the 20 most recent ride details.
    static func prune() {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).filter { $0.lastPathComponent.hasPrefix("ride-") }
        guard files.count > 20 else { return }
        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for f in sorted.dropFirst(20) { try? fm.removeItem(at: f) }
    }
    /// GET with cache fallback (cache is refreshed on every success).
    static func fetch(_ path: String, key: String) async throws -> JSON {
        do {
            let d = try await RutasAPI.data(path)
            let j = try JSONDecoder().decode(JSON.self, from: d)
            if let e = j["error"].string ?? j["off"].string { throw HubError.msg(e) }
            put(key, d)
            return j
        } catch {
            if let c = get(key) { return c }
            throw error
        }
    }
}

// MARK: Ride data

struct LiveState: Codable, Equatable {
    var id: String
    var url: String
    var names: [String]
    var sent: Int          // points already sent
    var failed: Bool       // WhatsApp send failed / not linked → offer the share sheet
}

struct RideDraft: Codable, Equatable {
    var id: String
    var mode: String
    var carplay: Bool
    var auto: Bool
    var start: Double                 // ms
    var name: String?
    var pts: [[Double]] = []          // [t_ms, lat, lon, alt, speed, hacc]
    var dist: Double = 0
    var moving: Double = 0
    var maxSpd: Double = 0
    var elevGain: Double = 0
    var live: LiveState?
    var asked = false                 // share prompt already answered

    var coords: [CLLocationCoordinate2D] { pts.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[2]) } }
    var lastT: Double { pts.last?[0] ?? start }
    var elapsed: Double { max(0, (lastT - start) / 1000) }
}

/// What the summary screen shows after a ride ends.
struct FinishedRide: Identifiable, Equatable {
    var id: String { draft.id }
    var draft: RideDraft
    var summary: JSON?
    var compare: JSON?
    var uploaded = false
    var error: String?
    var tooShort = false
}

/// A track to draw (from a local draft or from GET /rides/<id>).
struct RideTrack: Equatable {
    var coords: [CLLocationCoordinate2D]
    var speeds: [Double]
    var alts: [Double]
    var times: [Double]
    static func == (a: RideTrack, b: RideTrack) -> Bool { a.coords.count == b.coords.count && a.times.last == b.times.last }

    init(points: [[Double]]) {   // [t, lat, lon, alt, speed, ...]
        coords = points.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[2]) }
        alts = points.map { $0.count > 3 ? $0[3] : 0 }
        speeds = points.map { $0.count > 4 ? max(0, $0[4]) : 0 }
        times = points.map { $0[0] }
    }
    init(json: JSON) {
        self.init(points: json.array.map { p in p.array.map { $0.double ?? 0 } }.filter { $0.count >= 3 })
    }
    init(poly: JSON) {   // [[lat, lon]]
        let c = poly.array.compactMap { p -> CLLocationCoordinate2D? in
            guard let a = p[0].double, let b = p[1].double else { return nil }
            return CLLocationCoordinate2D(latitude: a, longitude: b)
        }
        coords = c; speeds = c.map { _ in 0 }; alts = c.map { _ in 0 }; times = c.map { _ in 0 }
    }
    /// Cumulative distance per point, metres.
    var cumDist: [Double] {
        var out: [Double] = []; var d = 0.0
        for i in coords.indices { if i > 0 { d += rDist(coords[i - 1], coords[i]) }; out.append(d) }
        return out
    }
}

// MARK: - Recorder (app-wide; keeps going in the background)

@MainActor
final class RideRecorder: NSObject, ObservableObject {
    static let shared = RideRecorder()

    @Published var ride: RideDraft?
    @Published var speed: Double = 0
    @Published var now = Date()
    @Published var carPlay = false
    @Published var auth: CLAuthorizationStatus = .notDetermined
    @Published var vsBest: Double?
    @Published var bestName: String?
    @Published var finished: FinishedRide?
    @Published var pending = 0
    @Published var liveError: String?
    @Published var liveBusy = false
    @Published var autoDetect: Bool = UserDefaults.standard.object(forKey: "rutasAuto") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoDetect, forKey: "rutasAuto"); updateIdle() }
    }

    private let lm = CLLocationManager()
    private let motion = CMMotionActivityManager()
    private var bgSession: AnyObject?
    private var routes: [JSON] = []
    private var profile: [(t: Double, d: Double)]?
    private var lastSave = Date.distantPast
    private var carGoneAt: Date?
    private var lastMotoPrompt = Date.distantPast
    private var ticker: Timer?
    private var liveLoop: Task<Void, Never>?
    private var booted = false
    private var motionOn = false

    // MARK: Files (Application Support/Rutas; removed on unlink)
    static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Rutas", isDirectory: true)
        try? FileManager.default.createDirectory(at: d.appendingPathComponent("pending"), withIntermediateDirectories: true)
        return d
    }
    private var currentURL: URL { Self.dir.appendingPathComponent("current.json") }
    private var stopsURL: URL { Self.dir.appendingPathComponent("live-stops.json") }
    private func pendingURL(_ id: String) -> URL { Self.dir.appendingPathComponent("pending/\(id).json") }

    // MARK: Boot (called at app launch, also when iOS relaunches us for a location event)
    func boot() {
        guard !booted else { return }
        booted = true
        lm.delegate = self
        auth = lm.authorizationStatus
        let un = UNUserNotificationCenter.current()
        un.delegate = self
        let start = UNNotificationAction(identifier: "START_MOTO", title: "Empezar en moto", options: [.foreground])
        un.setNotificationCategories([UNNotificationCategory(identifier: "RUTAS_MOTO", actions: [start], intentIdentifiers: [])])
        un.requestAuthorization(options: [.alert, .sound]) { _, _ in }

        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCarPlay() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkCarPlay(); Task { await self?.retryPending() } }
        }
        NotificationCenter.default.addObserver(forName: .origenUnlinked, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.discardAll() }
        }

        // Resume a ride that was in progress when the app was killed / crashed.
        if let d = try? Data(contentsOf: currentURL), let r = try? JSONDecoder().decode(RideDraft.self, from: d) {
            if Date().timeIntervalSince1970 * 1000 - r.lastT < 30 * 60 * 1000 {
                ride = r
                beginUpdates()
                if r.live != nil { startLiveLoop() }
            } else {
                ride = r
                finish(notify: false)
            }
        }
        checkCarPlay()
        updateIdle()
        Task { await retryPending() }
    }

    // MARK: CarPlay
    func checkCarPlay() {
        let car = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
        guard car != carPlay else { return }
        carPlay = car
        if car {
            carGoneAt = nil
            if ride == nil && autoDetect && ClaudeConfig.load().channelToken.isEmpty == false {
                start(mode: "car", auto: true)
                notify("Ruta en coche iniciada", "CarPlay conectado: ATRIO está grabando tu ruta.")
            }
        } else if ride?.mode == "car" {
            carGoneAt = Date()
        }
    }

    // MARK: Permissions
    func askPermission() {
        switch lm.authorizationStatus {
        case .notDetermined: lm.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: lm.requestAlwaysAuthorization()
        case .denied, .restricted: if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
        default: break
        }
    }

    // MARK: Start / stop
    func start(mode: String, auto: Bool = false) {
        guard ride == nil else { return }
        if lm.authorizationStatus == .notDetermined { lm.requestWhenInUseAuthorization() }
        ride = RideDraft(id: UUID().uuidString.lowercased(), mode: mode, carplay: carPlay, auto: auto, start: Date().timeIntervalSince1970 * 1000, asked: auto)
        vsBest = nil; bestName = nil; profile = nil; liveError = nil; speed = 0
        beginUpdates()
        save(force: true)
        Haptics.success()
        Task { await loadRoutes() }
        RideActivityBridge.start(ride!)
    }

    func setMode(_ m: String) {
        guard ride != nil, ride?.mode != m else { return }
        ride?.mode = m
        lm.activityType = m == "car" ? .automotiveNavigation : .otherNavigation
        Haptics.select()
        save(force: true)
    }

    private func beginUpdates() {
        guard let r = ride else { return }
        lm.stopMonitoringSignificantLocationChanges()
        lm.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        lm.distanceFilter = kCLDistanceFilterNone
        lm.activityType = r.mode == "car" ? .automotiveNavigation : .otherNavigation
        lm.pausesLocationUpdatesAutomatically = false
        lm.allowsBackgroundLocationUpdates = true
        lm.showsBackgroundLocationIndicator = true
        lm.startUpdatingLocation()
        bgSession = CLBackgroundActivitySession()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        now = Date()
        guard let r = ride else { return }
        // auto-stop: CarPlay gone for 3 min and standing still
        if let g = carGoneAt, Date().timeIntervalSince(g) > 180, speed < 1.0, r.mode == "car" {
            carGoneAt = nil
            finish(notify: true)
            return
        }
        save()
        if Int(now.timeIntervalSince1970) % 5 == 0 { RideActivityBridge.update(r, speed: speed, vsBest: vsBest) }
    }

    func stop() { finish(notify: false) }

    private func finish(notify n: Bool) {
        guard let r = ride else { return }
        ride = nil
        ticker?.invalidate(); ticker = nil
        lm.stopUpdatingLocation()
        bgSession = nil
        carGoneAt = nil
        speed = 0
        RideActivityBridge.end(r)
        if let l = r.live { stopLive(l.id) }
        liveLoop?.cancel(); liveLoop = nil
        try? FileManager.default.removeItem(at: currentURL)
        var f = FinishedRide(draft: r)
        if r.pts.count < 15 || r.dist < 100 {
            f.tooShort = true
        } else if let d = try? JSONEncoder().encode(r) {
            try? d.write(to: pendingURL(r.id), options: .atomic)
        }
        finished = f
        Haptics.success()
        if n { notify("Ruta guardada", "\(rModeName(r.mode)) · \(rFmtKm(r.dist)) en \(rFmtDur(r.elapsed))") }
        updateIdle()
        if !f.tooShort { Task { await upload(r) } }
    }

    func discardFinished() { finished = nil }

    private func save(force: Bool = false) {
        guard let r = ride, force || Date().timeIntervalSince(lastSave) > 10 else { return }
        lastSave = Date()
        if let d = try? JSONEncoder().encode(r) { try? d.write(to: currentURL, options: .atomic) }
    }

    /// Unlinked from the PC: stop everything and delete local ride data.
    private func discardAll() {
        if ride != nil { RideActivityBridge.end(ride!) }
        ride = nil; finished = nil
        ticker?.invalidate(); ticker = nil
        liveLoop?.cancel(); liveLoop = nil
        lm.stopUpdatingLocation(); lm.stopMonitoringSignificantLocationChanges()
        bgSession = nil
        try? FileManager.default.removeItem(at: Self.dir)
        pending = 0
    }

    // MARK: Upload (queued on disk until the PC confirms)
    private func body(_ r: RideDraft) -> [String: Any] {
        var b: [String: Any] = ["id": r.id, "mode": r.mode, "carplay": r.carplay, "points": r.pts]
        if let n = r.name, !n.isEmpty { b["name"] = n }
        return b
    }

    private func upload(_ r: RideDraft) async {
        do {
            let j = try await RutasAPI.call("/rides", body: body(r), timeout: 90)
            try? FileManager.default.removeItem(at: pendingURL(r.id))
            if finished?.id == r.id {
                finished?.summary = j["ride"]; finished?.compare = j["compare"].isNull ? nil : j["compare"]
                finished?.uploaded = true; finished?.error = nil
                if let c = finished?.compare, c["rank"].int == 1, (c["times"].int ?? 0) > 1 { Haptics.success() }
            }
            NotificationCenter.default.post(name: .rutasChanged, object: nil)
        } catch {
            if finished?.id == r.id { finished?.error = (error as? HubError)?.text ?? "Sin conexión con el PC" }
        }
        countPending()
    }

    func retryPending() async {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Self.dir.appendingPathComponent("pending"), includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f), let r = try? JSONDecoder().decode(RideDraft.self, from: d) else { continue }
            await upload(r)
        }
        // live links that still need their "stop"
        var stops = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: stopsURL))) ?? []
        for id in stops {
            if (try? await RutasAPI.call("/live/\(id)/stop", body: [String: Any]())) != nil { stops.removeAll { $0 == id } }
        }
        if let d = try? JSONEncoder().encode(stops) { try? d.write(to: stopsURL) }
        countPending()
    }

    private func countPending() {
        pending = ((try? FileManager.default.contentsOfDirectory(atPath: Self.dir.appendingPathComponent("pending").path)) ?? []).filter { $0.hasSuffix(".json") }.count
    }

    /// Rename / change mode of a ride that is still waiting to upload.
    func editPending(_ id: String, name: String?, mode: String?) {
        guard let d = try? Data(contentsOf: pendingURL(id)), var r = try? JSONDecoder().decode(RideDraft.self, from: d) else { return }
        if let name { r.name = name }
        if let mode { r.mode = mode }
        if let d = try? JSONEncoder().encode(r) { try? d.write(to: pendingURL(id), options: .atomic) }
        if finished?.id == id { finished?.draft = r }
    }

    // MARK: vs your best
    private func loadRoutes() async {
        if let j = try? await RutasAPI.call("/rides/routes") { routes = j["routes"].array; matchRoute() }
    }
    private func matchRoute() {
        guard profile == nil, let r = ride, let p = r.pts.first else { return }
        let here = CLLocationCoordinate2D(latitude: p[1], longitude: p[2])
        var best: (JSON, Double)?
        for rt in routes {
            guard let a = rt["start"][0].double, let b = rt["start"][1].double else { continue }
            let d = rDist(here, CLLocationCoordinate2D(latitude: a, longitude: b))
            if d < 300, d < (best?.1 ?? .infinity) { best = (rt, d) }
        }
        guard let (rt, _) = best else { return }
        let prof = rt["bestProfile"].array.compactMap { x -> (Double, Double)? in
            guard let t = x[0].double, let d = x[1].double else { return nil }; return (t, d)
        }
        guard prof.count > 2 else { return }
        profile = prof.map { (t: $0.0, d: $0.1) }
        bestName = rt["name"].string ?? "esta ruta"
    }
    private func updateVsBest() {
        guard let prof = profile, let r = ride, let last = prof.last, r.dist <= last.d else { if profile != nil { vsBest = nil }; return }
        var i = 1
        while i < prof.count && prof[i].d < r.dist { i += 1 }
        guard i < prof.count else { return }
        let a = prof[i - 1], b = prof[i]
        let f = b.d > a.d ? (r.dist - a.d) / (b.d - a.d) : 0
        let bestT = a.t + (b.t - a.t) * f
        let v = r.elapsed - bestT
        if let old = vsBest, (old < 0) != (v < 0) { Haptics.select() }
        vsBest = v
    }

    // MARK: Live location sharing
    func startLive(via: LiveVia) async {
        guard let r = ride else { return }
        ride?.asked = true
        liveBusy = true; defer { liveBusy = false }
        do {
            // only creates the link on the PC; nothing is sent from your WhatsApp account by JARVIS
            let j = try await RutasAPI.call("/live/start", body: ["mode": r.mode, "to": [String]()])
            guard let id = j["id"].string, let url = j["url"].string else { throw HubError.msg("Respuesta rara del PC") }
            ride?.live = LiveState(id: id, url: url, names: [], sent: max(0, (ride?.pts.count ?? 0) - 300), failed: false)
            liveError = nil
            Haptics.success()
            save(force: true)
            startLiveLoop()
            LiveShare.open(LiveShare.text(url, mode: r.mode), via: via)
        } catch {
            liveError = (error as? HubError)?.text ?? "No se pudo crear el enlace"
            Haptics.error()
        }
    }
    func skipShare() { ride?.asked = true; save(force: true) }

    private func startLiveLoop() {
        liveLoop?.cancel()
        liveLoop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pushLive()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
    private func pushLive() async {
        guard let r = ride, let l = r.live, r.pts.count > l.sent else { return }
        let chunk = r.pts[l.sent...].suffix(600).map { [$0[0], $0[1], $0[2], $0[4]] }
        let upto = r.pts.count
        do {
            _ = try await RutasAPI.call("/live/\(l.id)/point", body: ["points": chunk, "dist": r.dist, "dur": r.elapsed], timeout: 15)
            if ride?.live?.id == l.id { ride?.live?.sent = upto }
        } catch { /* offline: the unsent points go with the next try */ }
    }
    private func stopLive(_ id: String) {
        Task {
            if (try? await RutasAPI.call("/live/\(id)/stop", body: [String: Any]())) == nil {
                var s = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: stopsURL))) ?? []
                s.append(id)
                if let d = try? JSONEncoder().encode(s) { try? d.write(to: stopsURL) }
            }
        }
    }
    func shareLiveLink(via: LiveVia = .whatsapp) { if let r = ride, let l = r.live { LiveShare.open(LiveShare.text(l.url, mode: r.mode), via: via) } }

    // MARK: Idle watching (CarPlay / driving detection while not recording)
    private func updateIdle() {
        guard ride == nil else { return }
        let always = lm.authorizationStatus == .authorizedAlways
        if autoDetect && always {
            lm.startMonitoringSignificantLocationChanges()
            lm.desiredAccuracy = kCLLocationAccuracyHundredMeters
            lm.distanceFilter = 100
            lm.activityType = .automotiveNavigation
            lm.pausesLocationUpdatesAutomatically = true
            lm.allowsBackgroundLocationUpdates = true
            lm.showsBackgroundLocationIndicator = false
            lm.startUpdatingLocation()
            startMotion()
        } else {
            lm.stopMonitoringSignificantLocationChanges()
            lm.stopUpdatingLocation()
            stopMotion()
        }
    }
    private func startMotion() {
        guard !motionOn, CMMotionActivityManager.isActivityAvailable() else { return }
        motionOn = true
        motion.startActivityUpdates(to: .main) { [weak self] a in
            guard let a, a.automotive, a.confidence != .low else { return }
            MainActor.assumeIsolated { self?.suggestMoto() }
        }
    }
    private func stopMotion() { if motionOn { motion.stopActivityUpdates(); motionOn = false } }

    private func suggestMoto() {
        checkCarPlay()
        guard ride == nil, !carPlay, Date().timeIntervalSince(lastMotoPrompt) > 30 * 60 else { return }
        lastMotoPrompt = Date()
        let c = UNMutableNotificationContent()
        c.title = "¿Empezar ruta en moto?"
        c.body = "Parece que vas en marcha y no hay CarPlay. Toca para grabar la ruta."
        c.categoryIdentifier = "RUTAS_MOTO"
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "rutas-moto", content: c, trigger: nil))
    }

    private func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: Location samples
    fileprivate func handle(_ locs: [CLLocation]) {
        guard ride != nil else {
            // idle: wake-up from a location event → look at CarPlay; fast with no CarPlay → maybe a motorbike
            checkCarPlay()
            if autoDetect, let l = locs.last, l.speed > 8 { suggestMoto() }
            return
        }
        for l in locs {
            guard var r = ride, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 50 else { continue }
            let t = l.timestamp.timeIntervalSince1970 * 1000
            if let last = r.pts.last {
                guard t > last[0] else { continue }
                let dt = (t - last[0]) / 1000
                let d = rDist(CLLocationCoordinate2D(latitude: last[1], longitude: last[2]), l.coordinate)
                if d / max(dt, 0.5) > 90 { continue }       // GPS jump
                r.dist += d
                let spd = max(0, l.speed)
                if spd > 1 || d / max(dt, 0.5) > 1 { r.moving += dt }
                if l.verticalAccuracy > 0, l.verticalAccuracy < 15, abs(l.altitude - last[3]) < 30 { let up = l.altitude - last[3]; if up > 0.5 { r.elevGain += up } }
            }
            let spd = max(0, l.speed)
            if l.speedAccuracy >= 0, l.speedAccuracy < 3, spd < 90 { r.maxSpd = max(r.maxSpd, spd) }
            r.pts.append([t, l.coordinate.latitude, l.coordinate.longitude, l.altitude, spd, l.horizontalAccuracy])
            ride = r
            speed = spd
        }
        if profile == nil && !routes.isEmpty { matchRoute() }
        updateVsBest()
    }
}

extension RideRecorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { self.handle(locations) }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            self.auth = manager.authorizationStatus
            if manager.authorizationStatus == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }   // then ask for Always
            if self.ride != nil { self.beginUpdates() } else { self.updateIdle() }
        }
    }
}

extension RideRecorder: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let cat = response.notification.request.content.categoryIdentifier
        let act = response.actionIdentifier
        let link = response.notification.request.content.userInfo["link"] as? String
        await MainActor.run {
            if cat == "LATAS" { if let link, let u = URL(string: link) { _ = HubRouter.shared.handle(u) } }   // a month or year recap
            else if cat == "RUTAS_MOTO" && (act == "START_MOTO" || act == UNNotificationDefaultActionIdentifier) {
                self.start(mode: "moto")
                RideBridge.openRutas(live: true)
            } else if cat.isEmpty || cat == "RUTAS" {
                RideBridge.openRutas(live: self.ride != nil)
            }
        }
    }
}

extension Notification.Name { static let rutasChanged = Notification.Name("rutasChanged") }

// MARK: Sharing the live link yourself

enum LiveVia { case whatsapp, other }

enum LiveShare {
    static func text(_ url: String, mode: String) -> String {
        "\(mode == "car" ? "🚗" : "🏍") Estoy en ruta. Sígueme en directo:\n\(url)\n\nEl enlace deja de funcionar cuando llegue."
    }
    /// WhatsApp opens its own chat picker with the message ready: you pick the chats and press send.
    /// No WhatsApp on the phone (or "Otras apps") → the iOS share sheet.
    @MainActor static func open(_ text: String, via: LiveVia) {
        guard via == .whatsapp else { ShareSheet.present([text]); return }
        var ok = CharacterSet.urlQueryAllowed; ok.remove(charactersIn: "&+=?#")
        guard let enc = text.addingPercentEncoding(withAllowedCharacters: ok), let u = URL(string: "whatsapp://send?text=" + enc) else { ShareSheet.present([text]); return }
        UIApplication.shared.open(u) { opened in if !opened { Task { @MainActor in ShareSheet.present([text]) } } }
    }
}

// MARK: iOS share sheet from anywhere

enum ShareSheet {
    @MainActor static func present(_ items: [Any]) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene.windows.first?.rootViewController else { return }
        while let p = top.presentedViewController { top = p }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = top.view
        top.present(vc, animated: true)
    }
}
