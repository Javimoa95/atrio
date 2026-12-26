import AVFoundation
import BackgroundTasks
import ImageIO
import Network
import Photos
import PhotosUI
import SwiftUI
import UserNotifications
import Vision
import WidgetKit

// Ocio › Latas on the iPhone: the camera, the photos and the queue. Nothing here needs the PC: a photo is saved on the
// phone first, and goes to the PC (which recognises the drink) as soon as it answers.

@MainActor
final class LataStore: ObservableObject {
    static let shared = LataStore()
    static let bgId = "com.claudevision.latas.sync"
    @Published private(set) var queue: [LataFoto] = []
    private let fm = FileManager.default
    private let root: URL
    private var syncing = false, again = false, booted = false
    private let path = NWPathMonitor()

    private init() {
        root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Latas", isDirectory: true)
        for d in ["fotos", "mini", "cola", "latas"] {
            try? fm.createDirectory(at: root.appendingPathComponent(d, isDirectory: true), withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        }
        for u in (try? fm.contentsOfDirectory(at: root.appendingPathComponent("cola"), includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "json" {
            if let d = try? Data(contentsOf: u), let f = try? JSONDecoder().decode(LataFoto.self, from: d), LataRegla.validId(f.id) { queue.append(f) }
        }
        queue.sort { $0.at < $1.at }
    }
    nonisolated static func file(_ root: URL, _ dir: String, _ id: String) -> URL { root.appendingPathComponent(dir).appendingPathComponent(id + (dir == "cola" ? ".json" : ".jpg")) }
    private func file(_ dir: String, _ id: String) -> URL { Self.file(root, dir, id) }

    func boot() {
        guard !booted else { return }; booted = true
        path.pathUpdateHandler = { @Sendable p in if p.status == .satisfied { Task { @MainActor in await LataStore.shared.sync() } } }
        path.start(queue: DispatchQueue(label: "origen.latas.net"))
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in Task { @MainActor in await LataStore.shared.sync() } }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { LataStore.shared.plan() } }
    }

    // MARK: saving

    /// Saves the can on the phone. Only when that worked does it return true; album and PC come after.
    func add(_ data: Data, code: String?, free: Bool, price: Double?, at: Date, assetId: String?) async -> Bool {
        let id = UUID().uuidString.lowercased(), root = root
        let f = LataFoto(id: id, at: (at.timeIntervalSince1970 * 1000).rounded(), free: free, price: free ? nil : price, code: code)
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            guard let big = Self.jpeg(data, 2048, 0.82), let mini = Self.jpeg(data, 420, 0.72), let j = try? JSONEncoder().encode(f) else { return false }
            let o: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            do { try big.write(to: Self.file(root, "fotos", id), options: o); try mini.write(to: Self.file(root, "mini", id), options: o); try j.write(to: Self.file(root, "cola", id), options: o); return true } catch { return false }
        }.value
        guard ok else { return false }
        queue.append(f); changed()
        Task { await Self.toAlbum(data, assetId: assetId) }
        Task { await sync() }
        scheduleRecaps()
        return true
    }
    /// Smaller copy, turned the right way up and without the place it was taken.
    nonisolated static func jpeg(_ d: Data, _ side: Int, _ q: CGFloat) -> Data? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil),
              let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        return UIImage(cgImage: i).jpegData(compressionQuality: q)
    }

    /// The album "Latas" in Photos (it is in iCloud when iCloud Photos is on). A photo picked from the library is only added to it.
    nonisolated static func toAlbum(_ data: Data, assetId: String?) async {
        let st = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        UserDefaults.standard.set(st == .authorized ? "ok" : st == .limited ? "limited" : "denied", forKey: "latasAlbum")
        guard st == .authorized || (st == .limited && assetId == nil) else { return }
        var album: PHAssetCollection?
        if st == .authorized {
            let o = PHFetchOptions(); o.predicate = NSPredicate(format: "localizedTitle = %@", "Latas")
            album = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: o).firstObject
        }
        let old = assetId.flatMap { PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                var item: NSArray?
                if let old { item = [old] } else {
                    let r = PHAssetCreationRequest.forAsset(); r.addResource(with: .photo, data: data, options: nil)
                    if let p = r.placeholderForCreatedAsset { item = [p] }
                }
                guard st == .authorized, let item else { return }
                (album.flatMap { PHAssetCollectionChangeRequest(for: $0) } ?? PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "Latas")).addAssets(item)
            }
        } catch { NSLog("%@", "[Latas] album: \(error.localizedDescription)"); UserDefaults.standard.set("error", forKey: "latasAlbum") }
    }

    // MARK: sending

    private func request(_ sub: String, body: Data? = nil) -> URLRequest? {
        let cfg = ClaudeConfig.load(); guard !cfg.channelToken.isEmpty, let u = URL(string: cfg.baseURL.absoluteString + "/app/latas/" + sub) else { return nil }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: body == nil ? 15 : 60)
        r.setValue("Bearer \(cfg.channelToken)", forHTTPHeaderField: "Authorization")
        if let body { r.httpMethod = "POST"; r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }
    private struct Envio: Encodable { let id: String, at: Double, free: Bool, price: Double?, code: String?, photo: String, thumb: String }

    /// Sends what is waiting, oldest first, then refreshes the widget's numbers. Safe to call at any time.
    func sync() async {
        if syncing { again = true; return }
        syncing = true; defer { syncing = false }
        let bg = LataFondo(); bg.start()   // locking the phone right after the photo doesn't cut it off
        defer { bg.end() }
        var sent = false, reachable = true
        repeat {
            again = false
            for f in queue where reachable {
                guard let big = try? Data(contentsOf: file("fotos", f.id)), let mini = try? Data(contentsOf: file("mini", f.id)) else { continue }
                let latest = queue.first { $0.id == f.id } ?? f
                guard let body = try? JSONEncoder().encode(Envio(id: f.id, at: latest.at, free: latest.free, price: latest.price, code: latest.code, photo: big.base64EncodedString(), thumb: mini.base64EncodedString())),
                      let r = request("add", body: body) else { reachable = false; break }
                guard let (d, resp) = try? await URLSession.shared.data(for: r), let code = (resp as? HTTPURLResponse)?.statusCode else { reachable = false; break }
                if code == 200, (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["ok"] as? Bool == true {
                    let now = queue.first { $0.id == f.id }   // changed or deleted while it was travelling: tell the PC too
                    if now == nil { await post("remove", ["id": f.id]) }
                    else if let now, now != latest { await post("edit", ["id": f.id, "free": now.free, "price": now.price.map { $0 as Any } ?? NSNull()]) }
                    queue.removeAll { $0.id == f.id }; try? fm.removeItem(at: file("cola", f.id)); sent = true; changed()
                } else if code == 400 {   // the PC refuses this one: keep it, show why, go on with the rest
                    if let i = queue.firstIndex(where: { $0.id == f.id }) { queue[i].tries += 1; queue[i].error = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["error"] as? String; write(queue[i]) }
                } else { reachable = false }
            }
        } while again && reachable
        guard reachable else { return }
        for i in 0..<(sent ? 8 : 1) {   // the PC needs a few seconds per photo
            if i > 0 { try? await Task.sleep(for: .seconds(3)) }
            if await refreshSummary() == 0 { break }
        }
    }
    private func post(_ sub: String, _ o: [String: Any]) async {
        guard let b = try? JSONSerialization.data(withJSONObject: o), let r = request(sub, body: b) else { return }
        _ = try? await URLSession.shared.data(for: r)
    }
    private struct Remoto: Decodable { let month: String, n: Int, spent: Double, est: Bool, free: Int, fav: String, favN: Int, record: Int, working: Int }
    /// How many cans the PC is still working on, or 0 when it doesn't answer.
    private func refreshSummary() async -> Int {
        guard let r = request("widget"), let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200, let x = try? JSONDecoder().decode(Remoto.self, from: d) else { return 0 }
        save(LataResumen(month: x.month, n: x.n, spent: x.spent, est: x.est, free: x.free, fav: x.fav, favN: x.favN, record: x.record))
        if x.n > 0 { scheduleRecaps() }
        push(); return x.working
    }
    private var last: LataResumen?
    private func save(_ base: LataResumen) {
        var r = base; let k = LataRegla.month(.now)
        r.pendingMonth = k; r.pending = queue.filter { LataRegla.month(Date(timeIntervalSince1970: $0.at / 1000)) == k }.count
        guard r != last else { return }
        if LataGrupo.write(r) { last = r }
        WidgetCenter.shared.reloadTimelines(ofKind: "OrigenLatas")
    }
    private func changed() { save(last ?? LataGrupo.read() ?? LataResumen()); push() }
    /// Tells the open page that something changed.
    private func push() { HubWeb.current?.web?.evaluateJavaScript("window.onLatas&&window.onLatas()") }
    private func write(_ f: LataFoto) { if let d = try? JSONEncoder().encode(f) { try? d.write(to: file("cola", f.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) } }

    // MARK: later, by itself

    /// Asks iOS to wake the app for a moment when something is still waiting. iOS picks when.
    func plan() {
        guard !queue.isEmpty || PhoneStore.shared.hasPending else { return }
        let r = BGAppRefreshTaskRequest(identifier: Self.bgId); r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
    private func scheduleRecaps() {
        for a in LataRegla.recaps(.now) {
            let c = UNMutableNotificationContent(); c.title = a.title; c.body = a.body; c.sound = .default; c.categoryIdentifier = "LATAS"; c.userInfo = ["link": a.link]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: a.id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: a.when, repeats: false)))   // same id: replaces, never doubles
        }
    }

    // MARK: messages from the page

    func handle(_ m: [String: Any]) async -> [String: Any] {
        let id = m["id"] as? String ?? "", okId = LataRegla.validId(id)
        switch m["op"] as? String {
        case "state":
            return ["album": UserDefaults.standard.string(forKey: "latasAlbum") ?? "", "pending": queue.reversed().map { f -> [String: Any] in
                ["id": f.id, "at": f.at, "free": f.free, "price": f.price.map { $0 as Any } ?? NSNull(), "code": f.code ?? "", "error": f.error ?? ""] }]
        case "resumen":   // the page worked the month out on the phone: the widget shows the same, PC or no PC
            guard let k = m["month"] as? String, let n = m["n"] as? Int else { return ["ok": false] }
            save(LataResumen(month: k, n: n, spent: (m["spent"] as? NSNumber)?.doubleValue ?? 0, est: m["est"] as? Bool ?? false, free: m["free"] as? Int ?? 0, fav: m["fav"] as? String ?? "", favN: m["favN"] as? Int ?? 0, record: m["record"] as? Int ?? 0))
            return ["ok": true]
        case "sync": await sync(); return ["ok": true, "left": queue.count]
        case "img" where okId:
            guard let d = try? Data(contentsOf: file(m["small"] as? Bool == true ? "mini" : "fotos", id)) else { return ["ok": false] }
            return ["ok": true, "data": "data:image/jpeg;base64," + d.base64EncodedString()]
        case "can" where okId:   // the picture of a drink's can: fetched once, then kept here
            guard let v = (m["v"] as? NSNumber)?.int64Value, v > 0 else { return ["ok": false] }
            let dir = root.appendingPathComponent("latas"), f = dir.appendingPathComponent("\(id)_\(v).webp")
            var d = try? Data(contentsOf: f)
            if d == nil, let r = request("img/\(id)?c=1&v=\(v)"), let (x, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200, x.count > 200, x.count < 4_000_000 {
                for old in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where old.hasPrefix(id + "_") { try? fm.removeItem(at: dir.appendingPathComponent(old)) }
                try? x.write(to: f, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]); d = x
            }
            guard let d else { return ["ok": false] }
            return ["ok": true, "data": "data:image/webp;base64," + d.base64EncodedString()]
        case "set" where okId:
            guard let i = queue.firstIndex(where: { $0.id == id }) else { return ["ok": false] }
            queue[i].free = m["free"] as? Bool ?? queue[i].free
            queue[i].price = queue[i].free ? nil : (m["price"] as? Double).flatMap { $0 >= 0.01 && $0 <= 50 ? $0 : nil }
            write(queue[i]); changed(); return ["ok": true]
        case "forget" where okId:   // the copy in the app; the one in the Photos album is the user's
            queue.removeAll { $0.id == id }
            for d in ["cola", "fotos", "mini"] { try? fm.removeItem(at: file(d, id)) }
            changed(); return ["ok": true]
        default: return ["ok": false]
        }
    }
}

/// A little extra time from iOS, always given back (also when it runs out, or iOS would close the app).
@MainActor private final class LataFondo {
    private var id = UIBackgroundTaskIdentifier.invalid
    func start() { id = UIApplication.shared.beginBackgroundTask(withName: "latas") { [weak self] in MainActor.assumeIsolated { self?.end() } } }
    func end() { guard id != .invalid else { return }; UIApplication.shared.endBackgroundTask(id); id = .invalid }
}

// MARK: - Camera

final class LataCam: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureMetadataOutputObjectsDelegate {
    let session = AVCaptureSession()
    private let q = DispatchQueue(label: "origen.latas.cam")
    private let photo = AVCapturePhotoOutput(), meta = AVCaptureMetadataOutput()
    private var input: AVCaptureDeviceInput?
    @Published var ready = false
    @Published var denied = false
    @Published var front = false
    @Published var torch = false
    @Published var hasTorch = false
    @Published var code: String?
    private var codeAt = Date.distantPast
    private var done: ((Data?) -> Void)?

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { self.denied = !ok }
            guard ok else { return }
            self.q.async {
                if self.input == nil { self.setUp(front: false) }
                if !self.session.isRunning { self.session.startRunning() }
                let run = self.session.isRunning; DispatchQueue.main.async { self.ready = run }
            }
        }
    }
    func stop() { q.async { if self.session.isRunning { self.session.stopRunning() } } }

    private func setUp(front: Bool) {
        // the dual camera switches to macro by itself, which a barcode held close needs
        let d = front ? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            : AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back) ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        guard let d, let i = try? AVCaptureDeviceInput(device: d) else { return }
        session.beginConfiguration(); session.sessionPreset = .photo
        let old = input; if let old { session.removeInput(old) }
        if session.canAddInput(i) { session.addInput(i); input = i } else if let old { session.addInput(old) }
        if !session.outputs.contains(photo), session.canAddOutput(photo) { session.addOutput(photo) }
        if !session.outputs.contains(meta), session.canAddOutput(meta) { session.addOutput(meta); meta.setMetadataObjectsDelegate(self, queue: .main) }
        meta.metadataObjectTypes = [.ean13, .ean8, .upce].filter { meta.availableMetadataObjectTypes.contains($0) }
        if let c = photo.connection(with: .video), c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        session.commitConfiguration()
        if !front, let z = d.virtualDeviceSwitchOverVideoZoomFactors.first, (try? d.lockForConfiguration()) != nil { d.videoZoomFactor = CGFloat(truncating: z); d.unlockForConfiguration() }   // the normal 1× view
        let t = d.hasTorch; DispatchQueue.main.async { self.front = front; self.torch = false; self.hasTorch = t }
    }
    func flip() { let to = !front; q.async { self.setUp(front: to) } }
    func light() {
        let on = !torch
        q.async { guard let d = self.input?.device, d.hasTorch, (try? d.lockForConfiguration()) != nil else { return }; d.torchMode = on ? .on : .off; d.unlockForConfiguration(); DispatchQueue.main.async { self.torch = on } }
    }
    func focus(_ p: CGPoint) {
        q.async { guard let d = self.input?.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = p; d.focusMode = .autoFocus }
            if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = p; d.exposureMode = .continuousAutoExposure }
            d.unlockForConfiguration() }
    }
    func shoot(_ then: @escaping (Data?) -> Void) {
        guard done == nil else { return }; done = then
        q.async {
            guard self.session.isRunning, self.photo.connection(with: .video) != nil else { DispatchQueue.main.async { self.done = nil; then(nil) }; return }
            self.photo.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }
    /// The barcode on screen in the last few seconds, if any.
    var recentCode: String? { Date().timeIntervalSince(codeAt) < 6 ? code : nil }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto p: AVCapturePhoto, error: Error?) {
        let d = error == nil ? p.fileDataRepresentation() : nil
        DispatchQueue.main.async { let f = self.done; self.done = nil; f?(d) }
    }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput o: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let s = o.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first(where: LataRegla.validCode) else { return }
        codeAt = Date(); if s != code { code = s; UISelectionFeedbackGenerator().selectionChanged() }
    }
    /// A barcode inside a photo already taken.
    static func scan(_ d: Data) async -> String? {
        await Task.detached(priority: .userInitiated) {
            let r = VNDetectBarcodesRequest(); r.symbologies = [.ean13, .ean8, .upce]
            try? VNImageRequestHandler(data: d).perform([r])
            return r.results?.compactMap(\.payloadStringValue).first(where: LataRegla.validCode)
        }.value
    }
}

private struct LataPreview: UIViewRepresentable {
    let cam: LataCam
    final class V: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var pl: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onTap: ((CGPoint, CGPoint) -> Void)?
        @objc func tap(_ g: UITapGestureRecognizer) { let p = g.location(in: self); onTap?(p, pl.captureDevicePointConverted(fromLayerPoint: p)) }
    }
    let onTap: (CGPoint, CGPoint) -> Void
    func makeUIView(context: Context) -> V {
        let v = V(); v.pl.session = cam.session; v.pl.videoGravity = .resizeAspectFill; v.backgroundColor = .black; v.onTap = onTap
        v.addGestureRecognizer(UITapGestureRecognizer(target: v, action: #selector(V.tap))); return v
    }
    func updateUIView(_ v: V, context: Context) {}
}

struct LataCameraView: View {
    let close: (Bool) -> Void          // true: a can was saved
    @StateObject private var cam = LataCam()
    @State private var shot: Data?
    @State private var image: UIImage?
    @State private var code: String?
    @State private var assetId: String?
    @State private var takenAt = Date()
    @State private var picked: PhotosPickerItem?
    @State private var busy = false
    @State private var saved = false
    @State private var free = false
    @State private var flash = false
    @State private var priceText = ""
    @State private var problem: String?
    @State private var ring: CGPoint?
    @FocusState private var typing: Bool

    private let verde = Color(red: 61/255, green: 1, blue: 143/255), tinta = Color(red: 4/255, green: 33/255, blue: 15/255)
    private var badPrice: Bool { !free && !priceText.isEmpty && LataRegla.price(priceText) == nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image { review(image).transition(.opacity) } else { live.transition(.opacity) }
            if saved { done.transition(.scale(scale: 0.8).combined(with: .opacity)) }
        }
        .preferredColorScheme(.dark)
        .animation(.spring(duration: 0.4), value: image == nil).animation(.spring(duration: 0.4), value: saved)
        .onAppear { cam.start() }.onDisappear { cam.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in if image == nil { cam.start() } }
        .onChange(of: picked) { _, p in if let p { Task { await load(p) } } }
        .alert("No se pudo", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("Vale") {} } message: { Text(problem ?? "") }
    }

    // MARK: taking it
    private var live: some View {
        ZStack {
            LataPreview(cam: cam) { p, dev in cam.focus(dev); Haptics.soft(); withAnimation(.easeOut(duration: 0.2)) { ring = p }; Task { try? await Task.sleep(for: .seconds(0.9)); withAnimation { if ring == p { ring = nil } } } }
                .ignoresSafeArea().opacity(cam.ready ? 1 : 0).animation(.easeOut(duration: 0.3), value: cam.ready)
            GeometryReader { _ in if let ring { RoundedRectangle(cornerRadius: 12).stroke(verde, lineWidth: 1.5).frame(width: 74, height: 74).position(x: ring.x, y: ring.y) } }.ignoresSafeArea().allowsHitTesting(false)
            if flash { Color.white.ignoresSafeArea() }
            if cam.denied { noCamera }
            VStack(spacing: 0) {
                HStack {
                    round("xmark", "Cerrar") { close(false) }
                    Spacer()
                    if cam.hasTorch { round(cam.torch ? "bolt.fill" : "bolt.slash.fill", "Linterna", on: cam.torch) { cam.light() } }
                }.padding(.horizontal, 18).padding(.top, 8)
                Spacer()
                Group {
                    if cam.code != nil { Label("Código de barras leído", systemImage: "barcode.viewfinder").foregroundStyle(tinta).padding(.horizontal, 14).padding(.vertical, 9).background(verde, in: Capsule()) }
                    else if !cam.denied { Text("La lata, o tú con la lata").foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 9).background(.ultraThinMaterial, in: Capsule()) }
                }.font(.subheadline.weight(.semibold)).animation(.spring(duration: 0.35), value: cam.code).padding(.bottom, 22)
                HStack {
                    PhotosPicker(selection: $picked, matching: .images, photoLibrary: .shared()) { icon("photo.on.rectangle") }.accessibilityLabel("Elegir una foto")
                    Spacer()
                    Button(action: shoot) {
                        ZStack { Circle().stroke(.white, lineWidth: 4).frame(width: 80, height: 80); Circle().fill(verde).frame(width: 66, height: 66).scaleEffect(busy ? 0.85 : 1).animation(.spring(duration: 0.25), value: busy) }
                    }.buttonStyle(.plain).disabled(busy || !cam.ready).opacity(cam.ready ? 1 : 0.4).accessibilityLabel("Hacer la foto")
                    Spacer()
                    Button { Haptics.tap(); cam.flip() } label: { icon("arrow.triangle.2.circlepath.camera") }.accessibilityLabel("Cambiar de cámara")
                }.padding(.horizontal, 34).padding(.bottom, 26)
            }
        }
    }
    private var noCamera: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill").font(.system(size: 40, weight: .semibold)).foregroundStyle(verde)
            Text("ATRIO no puede usar la cámara").font(.title3.bold())
            Text("Actívala en Ajustes, o elige una foto que ya tengas.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Abrir Ajustes") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }.buttonStyle(.borderedProminent).tint(verde).foregroundStyle(tinta)
        }.padding(32)
    }
    private func icon(_ n: String) -> some View { Image(systemName: n).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white).frame(width: 52, height: 52).background(.ultraThinMaterial, in: Circle()) }
    private func round(_ n: String, _ l: String, on: Bool = false, _ f: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); f() } label: { Image(systemName: n).font(.system(size: 16, weight: .bold)).foregroundStyle(on ? tinta : .white).frame(width: 44, height: 44).background(on ? AnyShapeStyle(verde) : AnyShapeStyle(.ultraThinMaterial), in: Circle()) }.accessibilityLabel(l)
    }
    private func shoot() {
        guard !busy else { return }; busy = true; Haptics.success()
        withAnimation(.easeOut(duration: 0.08)) { flash = true }
        Task { try? await Task.sleep(for: .milliseconds(90)); withAnimation(.easeIn(duration: 0.2)) { flash = false } }
        let seen = cam.recentCode
        cam.shoot { d in
            guard let d else { busy = false; problem = "La cámara no hizo la foto. Prueba otra vez."; return }
            Task { await show(d, code: seen, at: .now, asset: nil) }
        }
    }
    private func load(_ p: PhotosPickerItem) async {
        busy = true; defer { picked = nil }
        guard let d = try? await p.loadTransferable(type: Data.self) else { busy = false; problem = "No pude abrir esa foto."; return }
        await show(d, code: nil, at: Self.date(d) ?? .now, asset: p.itemIdentifier)
    }
    private func show(_ d: Data, code c: String?, at: Date, asset: String?) async {
        let found = await LataCam.scan(d)
        let img = await Task.detached(priority: .userInitiated) { LataStore.jpeg(d, 1600, 0.85).flatMap { UIImage(data: $0) } }.value
        busy = false
        guard let img else { problem = "Esa foto no se puede leer."; return }
        shot = d; code = found ?? c; takenAt = at; assetId = asset; free = false; priceText = ""; image = img; cam.stop()
    }
    /// When a picked photo was taken, from the photo itself.
    static func date(_ d: Data) -> Date? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any], let e = p[kCGImagePropertyExifDictionary] as? [CFString: Any], let t = e[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f.date(from: t).flatMap { $0 <= Date() && $0.timeIntervalSince1970 > 1_400_000_000 ? $0 : nil }
    }

    // MARK: free or paid, and save
    private func review(_ img: UIImage) -> some View {
        ZStack(alignment: .bottom) {
            GeometryReader { g in Image(uiImage: img).resizable().scaledToFill().frame(width: g.size.width, height: g.size.height).clipped() }.ignoresSafeArea().ignoresSafeArea(.keyboard)
                .onTapGesture { typing = false }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    choice("Pagada", !free) { free = false }
                    choice("Gratis", free) { free = true; typing = false }
                }
                if !free {
                    HStack {
                        TextField("Precio habitual", text: $priceText).keyboardType(.decimalPad).focused($typing).font(.system(size: 19, weight: .semibold)).monospacedDigit()
                        Text("€").font(.system(size: 19, weight: .semibold)).foregroundStyle(.secondary)
                    }.padding(.horizontal, 16).frame(height: 52).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(badPrice ? Color.red : .clear, lineWidth: 1.5))
                    Text(badPrice ? "Escribe un precio como 1,95" : "Si lo dejas vacío, cuenta lo que suele costar.").font(.footnote).foregroundStyle(badPrice ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary)).padding(.top, -6)
                } else { Text("Contará 0 €, y verás lo que te has ahorrado.").font(.footnote).foregroundStyle(.secondary) }
                HStack(spacing: 10) {
                    Button { Haptics.tap(); typing = false; image = nil; shot = nil; cam.code = nil; cam.start() } label: { Text("Repetir").font(.headline).frame(maxWidth: .infinity).frame(height: 52).background(Color.white.opacity(0.13), in: Capsule()) }
                    Button { Task { await keep() } } label: {
                        ZStack { if busy { ProgressView().tint(tinta) } else { Text("Guardar").font(.headline) } }.foregroundStyle(tinta).frame(maxWidth: .infinity).frame(height: 52).background(verde, in: Capsule())
                    }.disabled(busy || saved || badPrice).opacity(badPrice ? 0.5 : 1)
                }.buttonStyle(.plain)
            }
            .foregroundStyle(.white).padding(18)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            .padding(.horizontal, 10).padding(.bottom, 10)
            .animation(.spring(duration: 0.35), value: free)
        }
    }
    private func choice(_ t: String, _ on: Bool, _ f: @escaping () -> Void) -> some View {
        Button { Haptics.select(); f() } label: { Text(t).font(.headline).foregroundStyle(on ? tinta : .white).frame(maxWidth: .infinity).frame(height: 44).background(on ? AnyShapeStyle(verde) : AnyShapeStyle(Color.white.opacity(0.1)), in: Capsule()) }
            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func keep() async {
        guard let shot, !busy, !saved else { return }; typing = false; busy = true
        let ok = await LataStore.shared.add(shot, code: code, free: free, price: free ? nil : LataRegla.price(priceText), at: takenAt, assetId: assetId)
        busy = false
        guard ok else { Haptics.error(); problem = "No se pudo guardar en el iPhone. ¿Queda espacio libre?"; return }
        Haptics.success(); saved = true
        try? await Task.sleep(for: .seconds(1.1)); close(true)
    }
    private var done: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(verde).symbolEffect(.bounce, value: saved)
            Text("Lata guardada").font(.title3.bold()); Text("Tu PC la reconocerá al conectar").font(.subheadline).foregroundStyle(.secondary)
        }.foregroundStyle(.white).padding(28).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    }
}

/// Opens the camera from anywhere: the Lock Screen shortcut, the page's button or a link.
@MainActor enum LataCamera {
    final class Host: UIHostingController<LataCameraView> {}
    private static var opening = false

    static func open() {
        guard !opening else { return }; opening = true
        Task {
            defer { opening = false }
            for _ in 0..<40 {   // right after launch the first screen may still be on its way
                if let top = top() {
                    if top is Host { return }
                    if top.viewIfLoaded?.window != nil, !top.isBeingPresented, !top.isBeingDismissed, UIApplication.shared.applicationState != .background {
                        let h = Host(rootView: LataCameraView { saved in finish(saved) })
                        h.modalPresentationStyle = .fullScreen; h.modalTransitionStyle = .crossDissolve
                        top.present(h, animated: true); return
                    }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
    private static func finish(_ saved: Bool) {
        guard let h = top() as? Host else { return }
        h.dismiss(animated: true) { if saved, let u = URL(string: "origen://hub/ocio/latas") { _ = HubRouter.shared.handle(u) } }
    }
    private static func top() -> UIViewController? {
        var c = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let p = c?.presentedViewController { c = p }
        return c
    }
}
