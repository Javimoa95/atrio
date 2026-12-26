import Combine
import SwiftUI
import WebKit
import QuickLook
import LocalAuthentication
import Security
import ObjectiveC
import HealthKit
import EventKit
import AVKit
import ActivityKit

/// The 4 ATRIO hubs (Sistemas, Trabajo, Banca, Ocio). Their screens are served live by the PC
/// (origen.example.com/app/ui/<hub>), so changing a hub never needs a reinstall.
/// Opened by origen://hub/<name>[/<page>] links (the home-screen icons) or from inside the app.
@MainActor
final class HubRouter: ObservableObject {
    static let shared = HubRouter()
    struct Route: Identifiable, Equatable { let hub: String; let page: String?; var id: String { hub + "/" + (page ?? "") } }
    @Published var route: Route?
    struct Native: Identifiable { let id: String }
    @Published var native: Native?
    @Published var sheet: Native?      // share card of a saved ride
    @Published var summary = false     // end-of-ride summary
    static let hubs = ["sistemas", "trabajo", "banca", "ocio"]

    /// origen://hub/sistemas or origen://hub/sistemas/red
    func handle(_ url: URL) -> Bool {
        guard url.scheme == "origen", url.host == "hub" else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let hub = parts.first?.lowercased(), Self.hubs.contains(hub) else { return true }
        let page = parts.count > 1 ? parts.dropFirst().joined(separator: "/").lowercased() : nil
        if hub == "ocio", page == "latas/foto" { LataCamera.open(); return true }   // the Lock Screen shortcut: straight to the camera, PC or no PC
        if route?.hub == hub, let page { HubWeb.current?.open(page: page) } else { route = Route(hub: hub, page: page) }
        return true
    }
}

struct HubScreen: View {
    let route: HubRouter.Route
    @ObservedObject private var router = HubRouter.shared
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var failed: String?

    static func bg(_ hub: String) -> Color {
        switch hub {
        case "trabajo": return Color(red: 0.047, green: 0.078, blue: 0.188)
        case "banca": return Color(red: 0.016, green: 0.125, blue: 0.106)
        case "ocio": return Color(red: 0.11, green: 0.035, blue: 0.086)
        default: return Color(red: 0.13, green: 0.11, blue: 0.094)
        }
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            HubScreen.bg(route.hub).ignoresSafeArea()
            HubWeb(route: route, loading: $loading, failed: $failed).ignoresSafeArea()
                .opacity(loading ? 0 : 1).animation(.easeOut(duration: 0.35), value: loading)
            if loading && failed == nil { ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity) }
            if let failed {
                VStack(spacing: 14) {
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 40, weight: .semibold))
                    Text("No llego a tu PC").font(.title3.bold())
                    Text(failed).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Reintentar") { self.failed = nil; loading = true; HubWeb.current?.reload() }
                        .buttonStyle(.borderedProminent).tint(.orange)
                }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
            }

        }
        .statusBarHidden(false)
        .fullScreenCover(item: $router.native) { n in
            if n.id == "ridelive" { RideLiveView() } else { NativeScreen(name: n.id) }
        }
        .sheet(item: $router.sheet) { n in
            RideCardScreen(id: String(n.id.dropFirst(5))).presentationBackground(Color.ocioBG).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $router.summary, onDismiss: { RideRecorder.shared.discardFinished() }) {
            RideSummaryView().presentationBackground(Color.ocioBG).presentationDragIndicator(.visible)
        }
        .onReceive(RideRecorder.shared.$finished.map { $0?.id }.removeDuplicates()) { id in
            // a ride just ended (stop button, CarPlay unplugged…): close the riding map, then show the summary
            guard id != nil else { return }
            if router.native?.id == "ridelive" {
                router.native = nil
                Task { try? await Task.sleep(for: .milliseconds(650)); router.summary = true }
            } else if router.native == nil && router.sheet == nil { router.summary = true }
        }
    }
}

/// Native SwiftUI screens shown on top of a hub page (they need GPS, Live Activities or the glasses SDK).
struct NativeScreen: View {
    let name: String
    @StateObject private var store = HubStore()
    @StateObject private var motion = PageMotion()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack(alignment: .topLeading) {
            Group {
                ContentView()
            }
            .environmentObject(store).environmentObject(motion)
            .background(Color.origenBG.ignoresSafeArea())
            Button { Haptics.tap(); dismiss() } label: {
                Image(systemName: "chevron.down").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(.ultraThinMaterial, in: Circle())
            }
            .padding(.leading, 14).padding(.top, 2)
        }
        .tint(.origenAccent)
        .task { await store.loadStatus() }
    }
}

struct HubWeb: UIViewRepresentable {
    let route: HubRouter.Route
    @Binding var loading: Bool
    @Binding var failed: String?
    static weak var current: Coordinator?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        let token = ClaudeConfig.load().channelToken
        // the page reads the key from here and sends it as a header; it never goes in a URL
        let win = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let ins = win?.safeAreaInsets ?? .zero
        // v2: real safe areas (notch / Dynamic Island / home bar), Face ID control key, the page's own back button
        let js = "window.ATRIO = { token: \(jsString(token)), native: true, v: 4, caps: [\"health\", \"cal\", \"rem\", \"native\", \"auth\", \"play\", \"island\", \"live\", \"rides\", \"snap\", \"calrep\", \"latas\", \"store\"], insets: { top: \(Int(ins.top)), bottom: \(Int(ins.bottom)) }, device: \(jsString(UIDevice.current.name)) };"
        cfg.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.add(context.coordinator, name: "origen")
        cfg.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "origenR")
        cfg.allowsInlineMediaPlayback = true
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        wv.scrollView.contentInsetAdjustmentBehavior = .never   // the page handles the notch/home bar itself
        wv.scrollView.bounces = false
        wv.allowsLinkPreview = false
        wv.navigationDelegate = context.coordinator
        wv.hideFormAccessoryBar()   // no Safari-style ^ v ✓ strip above the keyboard (the terminal has its own key bar)
        context.coordinator.web = wv
        HubWeb.current = context.coordinator
        context.coordinator.watchRides()
        context.coordinator.load()
        Task { @MainActor in LiveCenter.cleanup() }
        return wv
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}

    private func jsString(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        let arr = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(arr.dropFirst().dropLast())
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKScriptMessageHandlerWithReply, QLPreviewControllerDataSource {
        let parent: HubWeb
        weak var web: WKWebView?
        private var previewURL: URL?
        init(_ p: HubWeb) { parent = p }

        /// Opens the page kept on this iPhone straight away, PC or no PC. `fresh`: from the PC (the retry button).
        func load(fresh: Bool = false) {
            let cfg = ClaudeConfig.load()
            var comps = URLComponents(url: cfg.baseURL, resolvingAgainstBaseURL: false)!
            comps.path = "/app/ui/\(parent.route.hub)"
            if let p = parent.route.page { comps.queryItems = [URLQueryItem(name: "p", value: p)] }
            // with a saved copy at hand there is no point in waiting long for a PC that doesn't answer
            var req = URLRequest(url: comps.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: HubSnap.hasPage(parent.route.hub) ? 8 : 20)
            req.setValue("Bearer \(cfg.channelToken)", forHTTPHeaderField: "Authorization")
            showingCopy = false; lastRequest = req
            if !fresh, !cfg.channelToken.isEmpty, show(HubSnap.best(parent.route.hub)) { return }
            web?.load(req)
        }
        private var lastRequest: URLRequest?
        private var showingCopy = false

        /// No internet or the PC is off: show the page as it was last time. False when there is no copy yet.
        private func showCopy() -> Bool {
            if showingCopy { return true }
            return show(HubSnap.best(parent.route.hub, copy: true))
        }
        private func show(_ page: Data?) -> Bool {
            guard let web, let req = lastRequest, let url = req.url, let html = page,
                  let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html; charset=utf-8"]) else { return false }
            showingCopy = true; parent.failed = nil
            web.loadSimulatedRequest(req, response: resp, responseData: html)
            return true
        }
        private func fail(_ text: String) { if !showCopy() { parent.failed = text } }

        /// Fetches today's version of this page for the next time it opens, and the other three once a day.
        private func keepCopies() {
            let cfg = ClaudeConfig.load(), mine = parent.route.hub
            for hub in HubRouter.hubs where hub == mine || HubSnap.pageAge(hub) > 86_400 {
                guard let u = URL(string: cfg.baseURL.absoluteString + "/app/ui/" + hub) else { continue }
                var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                r.setValue("Bearer \(cfg.channelToken)", forHTTPHeaderField: "Authorization")
                URLSession.shared.dataTask(with: r) { d, resp, _ in
                    let code = (resp as? HTTPURLResponse)?.statusCode
                    if let d, code == 200 { HubSnap.savePage(hub, d) }
                    if code == 401, hub == mine { DispatchQueue.main.async { self.parent.failed = "La app no está autorizada en el PC. Vuelve a vincularla." } }
                }.resume()
            }
            HubSnap.prune()
        }
        func reload() { load(fresh: true) }

        // Ocio › Rutas: push the recorder state to the page (at most once a second while recording)
        private var rideSub: AnyCancellable?
        private var rideNote: AnyCancellable?
        private var rideChanged = false
        private var ridePend = -1
        func watchRides() {
            guard rideSub == nil else { return }
            rideNote = NotificationCenter.default.publisher(for: .rutasChanged).sink { [weak self] _ in self?.rideChanged = true }
            rideSub = RideRecorder.shared.objectWillChange
                .merge(with: NotificationCenter.default.publisher(for: .rutasChanged).map { _ in () })
                .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
                .sink { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.pushRide() } } }
        }
        @MainActor private func pushRide() {
            guard let web else { return }
            var s = RideBridge.state()
            let p = RideRecorder.shared.pending
            if rideChanged || (ridePend >= 0 && p != ridePend) { s["changed"] = true }
            rideChanged = false; ridePend = p
            guard let d = try? JSONSerialization.data(withJSONObject: s), let js = String(data: d, encoding: .utf8) else { return }
            web.evaluateJavaScript("window.onRide&&window.onRide(\(js))")
        }
        func open(page: String) { web?.evaluateJavaScript("window.origenOpen && window.origenOpen(\(parent.jsString(page)))") }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false; if parent.failed == nil { keepCopies() } }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { if !Self.cancelled(error) { fail(error.localizedDescription) } }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { if !Self.cancelled(error) { fail(error.localizedDescription) } }
        /// We stopped that load ourselves (to show the copy instead): not an error.
        private static func cancelled(_ e: Error) -> Bool { let n = e as NSError; return (n.domain == NSURLErrorDomain && n.code == NSURLErrorCancelled) || (n.domain == "WebKitErrorDomain" && n.code == 102) }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // only our own hub pages load inside; anything else (ssh://, https links) goes to iOS
            if let u = action.request.url, action.navigationType == .linkActivated || !(u.scheme == "https" || u.scheme == "http" || u.scheme == "about" || u.scheme == "blob") {
                UIApplication.shared.open(u); decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if let r = response.response as? HTTPURLResponse, r.statusCode == 401 { parent.failed = "La app no está autorizada en el PC. Vuelve a vincularla." }
            else if let r = response.response as? HTTPURLResponse, r.statusCode >= 500 {
                if HubSnap.hasPage(parent.route.hub) {
                    decisionHandler(.cancel)
                    DispatchQueue.main.async { self.fail("El PC no responde (\(r.statusCode)).") }
                    return
                }
                parent.failed = "El PC no responde (\(r.statusCode))."
            }
            decisionHandler(.allow)
        }

        func userContentController(_ uc: WKUserContentController, didReceive msg: WKScriptMessage) {
            guard let m = msg.body as? [String: Any], let type = m["type"] as? String else { return }
            switch type {
            case "haptic":
                switch m["style"] as? String {
                case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
                case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
                case "selection": UISelectionFeedbackGenerator().selectionChanged()
                case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            case "native":
                if let s = m["screen"] as? String {
                    if s == "rutas" { Task { @MainActor in RideBridge.handle("open", [:]) } }   // Rutas now lives in Ocio; only the riding map is native
                    else if s == "gafas" { Task { @MainActor in HubRouter.shared.native = .init(id: s) } }
                }
            case "ride":     // Ocio › Rutas: start / open / stop / auto / retry / perm / card
                if let a = m["action"] as? String { Task { @MainActor in RideBridge.handle(a, m) } }
            case "lata":     // Ocio › Latas: the can camera
                Task { @MainActor in LataCamera.open() }
            case "fresh":    // the kept page can't talk to a PC that does answer: open the PC's own
                if showingCopy { load(fresh: true) }
            case "close":
                Task { @MainActor in HubRouter.shared.route = nil }
            case "island":   // in-app message out of the Dynamic Island
                if let t = m["text"] as? String { let k = m["kind"] as? String ?? "ok"; Task { @MainActor in IslandPill.shared.show(text: t, kind: k) } }
            case "live":     // a hub job as a Live Activity (island + Lock Screen)
                let hub = parent.route.hub; Task { @MainActor in LiveCenter.handle(m, hub: hub) }
            case "open":
                if let s = m["url"] as? String, let u = URL(string: s) { UIApplication.shared.open(u) }
            case "download":
                if let path = m["path"] as? String, let name = m["name"] as? String { Task { await download(path: path, name: name) } }
            default: break
            }
        }

        /// Messages that answer back (a JS promise). controlKey: Face ID, then the secret that lets this phone
        /// use the terminal and screen control. It lives only in this iPhone's Keychain; the PC approves it once.
        func userContentController(_ uc: WKUserContentController, didReceive msg: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
            guard let m = msg.body as? [String: Any], let type = m["type"] as? String else { replyHandler(nil, "bad message"); return }
            switch type {
            case "controlKey":
                let ctx = LAContext()
                ctx.localizedCancelTitle = "Cancelar"
                ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Controlar tu PC desde el móvil") { ok, _ in
                    DispatchQueue.main.async {
                        if ok, let k = ControlKey.getOrCreate() { replyHandler(["key": k], nil) }
                        else { replyHandler(["error": ok ? "No pude guardar la clave en el llavero" : "Face ID cancelado"], nil) }
                    }
                }
            case "snap":   // the page's data, kept for when there is no connection
                HubSnap.handle(m) { replyHandler($0, nil) }
            case "store":   // habits, notes, pádel and Latas: kept on this iPhone
                Task { @MainActor in replyHandler(await PhoneStore.shared.handle(m), nil) }
            case "latas":   // Ocio › Latas: photos on this phone and the ones still waiting for the PC
                Task { @MainActor in replyHandler(await LataStore.shared.handle(m), nil) }
            case "rideState":   // the GPS recorder's state for Ocio › Rutas
                Task { @MainActor in replyHandler(RideBridge.state(), nil) }
            case "health":   // Apple Health for the Trabajo hub (read-only)
                let detail = m["detail"] as? Bool ?? false
                Task { @MainActor in replyHandler(detail ? await HealthReader.detail() : await HealthReader.today(), nil) }
            case "cal", "rem":   // the iPhone's own Calendar and Reminders (every account on the phone)
                Task { @MainActor in replyHandler(await PhoneCal.handle(type, m), nil) }
            case "auth":   // a bank's own sign-in page in a sheet; we stop when it sends you back to the return address
                guard let s = m["url"] as? String, let u = URL(string: s), u.scheme == "https", let prefix = m["prefix"] as? String, prefix.hasPrefix("https://") else { replyHandler(["error": "Dirección no válida"], nil); return }
                Task { @MainActor in
                    let vc = AuthSheet(url: u, prefix: prefix) { replyHandler($0, nil) }
                    let nav = UINavigationController(rootViewController: vc)
                    self.topController()?.present(nav, animated: true)
                }
            case "play":   // a film from the PC (Jellyfin through the app's own gateway) in the iOS player
                let cfg = ClaudeConfig.load()
                guard let s = m["url"] as? String, s.hasPrefix(cfg.baseURL.absoluteString + "/app/jf/v/"), let u = URL(string: s) else { replyHandler(["error": "Vídeo no válido"], nil); return }
                let start = m["startAt"] as? Double ?? 0, title = m["title"] as? String ?? ""
                Task { @MainActor in
                    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                    try? AVAudioSession.sharedInstance().setActive(true)
                    let asset = AVURLAsset(url: u, options: ["AVURLAssetHTTPHeaderFieldsKey": ["Authorization": "Bearer \(cfg.channelToken)"]])
                    let item = AVPlayerItem(asset: asset)
                    let meta = AVMutableMetadataItem(); meta.identifier = .commonIdentifierTitle; meta.value = title as NSString; meta.extendedLanguageTag = "und"
                    item.externalMetadata = [meta]
                    let player = AVPlayer(playerItem: item)
                    let pvc = FilmPlayer(); pvc.player = player; pvc.allowsPictureInPicturePlayback = true; pvc.canStartPictureInPictureAutomaticallyFromInline = true
                    pvc.onClose = { pos, dur in replyHandler(["pos": pos, "dur": dur], nil) }
                    pvc.modalPresentationStyle = .fullScreen
                    self.topController()?.present(pvc, animated: true) {
                        if start > 1 { player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 2, preferredTimescale: 600)) { _ in player.play() } }
                        else { player.play() }
                    }
                }
            default: replyHandler(nil, "unknown")
            }
        }

        /// Fetches a PC file with the app's key and shows it in Quick Look (view, share, save to Files/Photos).
        @MainActor private func download(path: String, name: String) async {
            let cfg = ClaudeConfig.load()
            guard let url = URL(string: cfg.baseURL.absoluteString + "/app" + path) else { return }
            var req = URLRequest(url: url, timeoutInterval: 900)
            req.setValue("Bearer \(cfg.channelToken)", forHTTPHeaderField: "Authorization")
            _ = try? await web?.evaluateJavaScript("typeof toast==='function'&&toast('Descargando…')")
            do {
                let (tmp, resp) = try await URLSession.shared.download(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let safe = name.replacingOccurrences(of: "/", with: "_")
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent(safe)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                previewURL = dest
                let ql = QLPreviewController(); ql.dataSource = self
                topController()?.present(ql, animated: true)
            } catch {
                _ = try? await web?.evaluateJavaScript("typeof toast==='function'&&toast('No se pudo descargar','err')")
            }
        }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { previewURL == nil ? 0 : 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { previewURL! as NSURL }

        func topController() -> UIViewController? {
            var c = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
            while let p = c?.presentedViewController { c = p }
            return c
        }
    }
}


/// The phone's control key: 32 random bytes, kept in the Keychain on this device only (never synced or backed up).
enum ControlKey {
    private static let account = "origen-control-key"
    static func getOrCreate() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, let s = String(data: d, encoding: .utf8), s.count >= 32 { return s }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let key = bytes.map { String(format: "%02x", $0) }.joined()
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account, kSecValueData as String: Data(key.utf8),
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account] as CFDictionary)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess ? key : nil
    }
}


extension WKWebView {
    /// WKWebView puts a form bar (previous / next / done) above the keyboard. Our pages bring their own key bars,
    /// so swap the content view for a subclass whose inputAccessoryView is nil.
    func hideFormAccessoryBar() {
        guard let content = scrollView.subviews.first(where: { String(describing: type(of: $0)).hasPrefix("WKContent") }) else { return }
        let base: AnyClass = type(of: content)
        let name = "\(NSStringFromClass(base))_OrigenNoBar"
        var cls: AnyClass? = NSClassFromString(name)
        if cls == nil, let c = objc_allocateClassPair(base, name, 0) {
            let none: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
            class_addMethod(c, #selector(getter: UIResponder.inputAccessoryView), imp_implementationWithBlock(none), "@@:")
            objc_registerClassPair(c)
            cls = c
        }
        if let cls { object_setClass(content, cls) }
    }
}


/// Reads today's Apple Health numbers for the Trabajo hub. Read-only: ATRIO never writes to Health.
enum HealthReader {
    static let store = HKHealthStore()
    private static var reads: Set<HKObjectType> {
        [HKQuantityType(.stepCount), HKQuantityType(.activeEnergyBurned), HKQuantityType(.appleExerciseTime),
         HKQuantityType(.restingHeartRate), HKQuantityType(.distanceWalkingRunning), HKCategoryType(.sleepAnalysis), HKObjectType.workoutType()]
    }

    @MainActor static func today() async -> [String: Any] {
        guard HKHealthStore.isHealthDataAvailable() else { return ["error": "Salud no está disponible en este iPhone"] }
        do { try await store.requestAuthorization(toShare: [], read: reads) }   // the iOS sheet only shows the first time
        catch { return ["error": "Salud no dio permiso: \(error.localizedDescription)"] }
        let cal = Calendar.current, now = Date(), sod = cal.startOfDay(for: now)
        async let steps = sum(.stepCount, .count(), from: sod, to: now)
        async let kcal = sum(.activeEnergyBurned, .kilocalorie(), from: sod, to: now)
        async let ex = sum(.appleExerciseTime, .minute(), from: sod, to: now)
        async let hr = latest(.restingHeartRate, HKUnit.count().unitDivided(by: .minute()))
        async let sleep = sleepMinutes(since: cal.date(byAdding: .hour, value: -18, to: sod)!, to: now)
        async let wos = workouts(since: cal.date(byAdding: .day, value: -7, to: sod)!, limit: 6)
        var week: [[String: Any]] = []
        for i in (0..<7).reversed() {
            let d = cal.date(byAdding: .day, value: -i, to: sod)!, e = cal.date(byAdding: .day, value: 1, to: d)!
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
            week.append(["day": f.string(from: d), "steps": await sum(.stepCount, .count(), from: d, to: min(e, now))])
        }
        var r: [String: Any] = ["steps": await steps, "kcal": await kcal, "exerciseMin": await ex, "sleepMin": await sleep, "workouts": await wos, "week": week]
        if let h = await hr { r["restingHR"] = h }
        return r
    }

    @MainActor static func detail() async -> [String: Any] {
        guard HKHealthStore.isHealthDataAvailable() else { return ["error": "Salud no está disponible en este iPhone"] }
        do { try await store.requestAuthorization(toShare: [], read: reads.union([HKQuantityType(.vo2Max), HKQuantityType(.bodyMass), HKQuantityType(.heartRate)])) }
        catch { return ["error": "Salud no dio permiso: \(error.localizedDescription)"] }
        let cal = Calendar.current, now = Date(), sod = cal.startOfDay(for: now)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        var days: [[String: Any]] = []
        for i in (0..<30).reversed() {
            let d = cal.date(byAdding: .day, value: -i, to: sod)!, e = min(cal.date(byAdding: .day, value: 1, to: d)!, now)
            async let st = sum(.stepCount, .count(), from: d, to: e)
            async let kc = sum(.activeEnergyBurned, .kilocalorie(), from: d, to: e)
            async let ex = sum(.appleExerciseTime, .minute(), from: d, to: e)
            async let km = sum(.distanceWalkingRunning, .meter(), from: d, to: e)
            days.append(["day": f.string(from: d), "steps": await st, "kcal": await kc, "ex": await ex, "km": await km / 1000])
        }
        var sleep: [[String: Any]] = []
        for i in (0..<14).reversed() {
            let d = cal.date(byAdding: .day, value: -i, to: sod)!
            let m = await sleepMinutes(since: cal.date(byAdding: .hour, value: -6, to: d)!, to: cal.date(byAdding: .hour, value: 14, to: d)!)
            sleep.append(["day": f.string(from: d), "min": m])
        }
        async let wos = workouts(since: cal.date(byAdding: .day, value: -365, to: sod)!, limit: 600)
        async let vo2 = latest(.vo2Max, HKUnit(from: "ml/kg*min"))
        async let kg = latest(.bodyMass, .gramUnit(with: .kilo))
        async let rhr = latest(.restingHeartRate, HKUnit.count().unitDivided(by: .minute()))
        var r: [String: Any] = ["days": days, "sleep": sleep, "workouts": await wos]
        if let v = await vo2 { r["vo2max"] = v }
        if let v = await kg { r["weight"] = v }
        if let v = await rhr { r["restingHR"] = v }
        return r
    }

    private static func sum(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, from: Date, to: Date) async -> Double {
        await withCheckedContinuation { c in
            let q = HKStatisticsQuery(quantityType: HKQuantityType(id), quantitySamplePredicate: HKQuery.predicateForSamples(withStart: from, end: to), options: .cumulativeSum) { _, st, _ in
                c.resume(returning: st?.sumQuantity()?.doubleValue(for: unit) ?? 0)
            }
            store.execute(q)
        }
    }

    private static func latest(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) async -> Double? {
        await withCheckedContinuation { c in
            let q = HKSampleQuery(sampleType: HKQuantityType(id), predicate: HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-7 * 86400), end: nil),
                                  limit: 1, sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]) { _, s, _ in
                c.resume(returning: (s?.first as? HKQuantitySample)?.quantity.doubleValue(for: unit))
            }
            store.execute(q)
        }
    }

    /// Last night's sleep. iPhone and Watch both log it, so count the source that recorded the most, not their sum.
    private static func sleepMinutes(since: Date, to: Date) async -> Double {
        await withCheckedContinuation { c in
            let q = HKSampleQuery(sampleType: HKCategoryType(.sleepAnalysis), predicate: HKQuery.predicateForSamples(withStart: since, end: to), limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, s, _ in
                let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                        HKCategoryValueSleepAnalysis.asleepDeep.rawValue, HKCategoryValueSleepAnalysis.asleepREM.rawValue]
                var bySource: [String: Double] = [:]
                for x in (s as? [HKCategorySample]) ?? [] where asleep.contains(x.value) {
                    bySource[x.sourceRevision.source.bundleIdentifier, default: 0] += x.endDate.timeIntervalSince(x.startDate) / 60
                }
                c.resume(returning: bySource.values.max() ?? 0)
            }
            store.execute(q)
        }
    }

    private static func workouts(since: Date, limit: Int) async -> [[String: Any]] {
        await withCheckedContinuation { c in
            let q = HKSampleQuery(sampleType: .workoutType(), predicate: HKQuery.predicateForSamples(withStart: since, end: nil), limit: limit,
                                  sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]) { _, s, _ in
                let list: [[String: Any]] = ((s as? [HKWorkout]) ?? []).map { w in
                    var d: [String: Any] = ["name": name(w.workoutActivityType), "kind": Int(w.workoutActivityType.rawValue), "min": w.duration / 60, "start": w.startDate.timeIntervalSince1970 * 1000]
                    if let hr = w.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())) { d["hr"] = hr }
                    if let k = w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie()) { d["kcal"] = k }
                    if let m = w.totalDistance?.doubleValue(for: .meter()), m > 0 { d["km"] = m / 1000 }
                    return d
                }
                c.resume(returning: list)
            }
            store.execute(q)
        }
    }

    private static func name(_ t: HKWorkoutActivityType) -> String {
        switch t {
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Fuerza"
        case .running: return "Carrera"
        case .walking: return "Caminata"
        case .cycling: return "Bici"
        case .swimming: return "Natación"
        case .highIntensityIntervalTraining: return "HIIT"
        case .yoga: return "Yoga"
        case .paddleSports, .racquetball, .squash, .tennis, .tableTennis, .badminton, .pickleball: return "Pádel / raqueta"
        case .soccer: return "Fútbol"
        case .hiking: return "Senderismo"
        case .elliptical: return "Elíptica"
        case .rowing: return "Remo"
        case .coreTraining: return "Core"
        case .crossTraining: return "Cross training"
        case .dance, .cardioDance, .socialDance: return "Baile"
        default: return "Entreno"
        }
    }
}


/// The iPhone's own Calendar and Reminders through EventKit: every account on the phone (iCloud, Google, Exchange…).
/// Hub pages read and change them through the "cal" / "rem" messages; nothing goes through the PC.
@MainActor enum PhoneCal {
    static let store = EKEventStore()
    private static func ms(_ d: Date?) -> Any { d.map { $0.timeIntervalSince1970 * 1000 } ?? NSNull() }
    private static func date(_ v: Any?) -> Date? { (v as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? (v as? Int).map { Date(timeIntervalSince1970: Double($0) / 1000) } }
    private static func hex(_ c: CGColor?) -> String {
        guard let c, let comps = UIColor(cgColor: c).cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components, comps.count >= 3 else { return "#7fb8ff" }
        return String(format: "#%02x%02x%02x", Int(comps[0] * 255), Int(comps[1] * 255), Int(comps[2] * 255))
    }

    static func handle(_ type: String, _ m: [String: Any]) async -> [String: Any] {
        do {
            if type == "cal" {
                guard try await store.requestFullAccessToEvents() else { return ["denied": true] }
                return try cal(m)
            } else {
                guard try await store.requestFullAccessToReminders() else { return ["denied": true] }
                return try await rem(m)
            }
        } catch { return ["error": error.localizedDescription] }
    }

    // MARK: Calendar
    private static func calInfo(_ c: EKCalendar) -> [String: Any] {
        ["id": c.calendarIdentifier, "title": c.title, "color": hex(c.cgColor), "source": c.source.title, "writable": c.allowsContentModifications]
    }
    private static func evInfo(_ e: EKEvent) -> [String: Any] {
        var d: [String: Any] = ["id": e.eventIdentifier ?? "", "title": e.title ?? "", "start": ms(e.startDate), "end": ms(e.endDate), "allDay": e.isAllDay,
                                "cal": e.calendar.calendarIdentifier, "calTitle": e.calendar.title, "color": hex(e.calendar.cgColor), "source": e.calendar.source.title,
                                "recurring": e.hasRecurrenceRules, "writable": e.calendar.allowsContentModifications]
        if let l = e.location, !l.isEmpty { d["location"] = l }
        if let n = e.notes, !n.isEmpty { d["notes"] = n }
        if let u = e.url { d["url"] = u.absoluteString }
        if let a = e.alarms?.first { d["alarm"] = Int(-a.relativeOffset / 60) }
        if let r = e.recurrenceRules?.first {
            d["repeat"] = [EKRecurrenceFrequency.daily: "daily", .weekly: "weekly", .monthly: "monthly", .yearly: "yearly"][r.frequency] ?? "none"
            d["every"] = r.interval
            let days = r.daysOfTheWeek ?? [], cal = Calendar.current
            if r.frequency == .weekly, !days.isEmpty { d["days"] = days.map { $0.dayOfTheWeek.rawValue } }
            if let u = r.recurrenceEnd?.endDate { d["until"] = ms(u) }
            // rules the hub's form can't write; the plain "same day every month" isn't one of them
            let sameDay = (r.daysOfTheMonth ?? []).allSatisfy { $0.intValue == cal.component(.day, from: e.startDate) }
            let sameMonth = (r.monthsOfTheYear ?? []).allSatisfy { $0.intValue == cal.component(.month, from: e.startDate) }
            if (e.recurrenceRules?.count ?? 0) > 1 || (r.frequency != .weekly && !days.isEmpty) || !sameDay || !sameMonth
                || !(r.setPositions ?? []).isEmpty || !(r.daysOfTheYear ?? []).isEmpty || !(r.weeksOfTheYear ?? []).isEmpty { d["custom"] = true }
        }
        return d
    }
    /// The rule the form asks for: every n days/weeks/months/years, on some weekdays (1 = Sunday … 7 = Saturday). An end date that was there stays.
    private static func rule(_ ev: [String: Any], keeping old: EKRecurrenceRule?) -> EKRecurrenceRule? {
        let fq: [String: EKRecurrenceFrequency] = ["daily": .daily, "weekly": .weekly, "monthly": .monthly, "yearly": .yearly]
        guard let f = (ev["repeat"] as? String).flatMap({ fq[$0] }) else { return nil }
        let days = f == .weekly ? (ev["days"] as? [Int] ?? []).compactMap { EKWeekday(rawValue: $0) }.map { EKRecurrenceDayOfWeek($0) } : []
        let end = old?.recurrenceEnd.map { o in o.endDate.map { EKRecurrenceEnd(end: $0) } ?? EKRecurrenceEnd(occurrenceCount: max(1, o.occurrenceCount)) }
        return EKRecurrenceRule(recurrenceWith: f, interval: max(1, ev["every"] as? Int ?? 1), daysOfTheWeek: days.isEmpty ? nil : days,
                                daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: end)
    }
    /// One occurrence of an event: recurring events share an id, so the occurrence's start picks the right one.
    private static func find(_ id: String, _ start: Date?) -> EKEvent? {
        if let start {
            let p = store.predicateForEvents(withStart: start.addingTimeInterval(-60), end: start.addingTimeInterval(60), calendars: nil)
            if let e = store.events(matching: p).first(where: { $0.eventIdentifier == id }) { return e }
        }
        return store.event(withIdentifier: id)
    }
    private static func cal(_ m: [String: Any]) throws -> [String: Any] {
        switch m["op"] as? String {
        case "calendars":
            return ["calendars": store.calendars(for: .event).map(calInfo), "default": store.defaultCalendarForNewEvents?.calendarIdentifier ?? ""]
        case "events":
            let from = date(m["from"]) ?? Date(), to = date(m["to"]) ?? from.addingTimeInterval(7 * 86400)
            var out: [[String: Any]] = []
            var a = from   // EventKit only searches 4 years at a time
            while a < to {
                let b = min(a.addingTimeInterval(4 * 365 * 86400 - 86400), to)
                out += store.events(matching: store.predicateForEvents(withStart: a, end: b, calendars: nil)).map(evInfo)
                a = b
            }
            return ["events": out]
        case "save":
            guard let ev = m["ev"] as? [String: Any] else { return ["error": "Falta el evento"] }
            let e: EKEvent
            if let id = ev["id"] as? String, !id.isEmpty {
                guard let f = find(id, date(ev["occ"])) else { return ["error": "No encuentro el evento"] }
                e = f
            } else { e = EKEvent(eventStore: store) }
            e.title = (ev["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Evento"
            e.isAllDay = ev["allDay"] as? Bool ?? false
            if let s = date(ev["start"]) { e.startDate = s }
            if let en = date(ev["end"]) { e.endDate = en } else if e.endDate == nil { e.endDate = e.startDate.addingTimeInterval(3600) }
            e.location = (ev["location"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            e.notes = (ev["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let cid = ev["cal"] as? String, let c = store.calendar(withIdentifier: cid) { e.calendar = c }
            if e.calendar == nil { e.calendar = store.defaultCalendarForNewEvents }
            e.alarms = nil
            if let a = ev["alarm"] as? Int, a >= 0 { e.addAlarm(EKAlarm(relativeOffset: TimeInterval(-a * 60))) }
            if ev["repeat"] is String { e.recurrenceRules = rule(ev, keeping: e.recurrenceRules?.first).map { [$0] } }   // not sent = leave the rule alone
            try store.save(e, span: (m["span"] as? String) == "future" ? .futureEvents : .thisEvent, commit: true)
            return ["ok": true, "id": e.eventIdentifier ?? ""]
        case "delete":
            guard let id = m["id"] as? String, let e = find(id, date(m["occ"])) else { return ["error": "No encuentro el evento"] }
            try store.remove(e, span: (m["span"] as? String) == "future" ? .futureEvents : .thisEvent, commit: true)
            return ["ok": true]
        default: return ["error": "op desconocida"]
        }
    }

    // MARK: Reminders
    private static func remInfo(_ r: EKReminder) -> [String: Any] {
        var d: [String: Any] = ["id": r.calendarItemIdentifier, "title": r.title ?? "", "done": r.isCompleted, "list": r.calendar.calendarIdentifier, "priority": r.priority]
        if let n = r.notes, !n.isEmpty { d["notes"] = n }
        if let c = r.dueDateComponents, let dd = Calendar.current.date(from: c) { d["due"] = ms(dd); d["dueTime"] = c.hour != nil }
        if let c = r.completionDate { d["doneAt"] = ms(c) }
        if let u = r.url { d["url"] = u.absoluteString }
        return d
    }
    private static func fetch(_ p: NSPredicate) async -> [EKReminder] {
        await withCheckedContinuation { c in store.fetchReminders(matching: p) { c.resume(returning: $0 ?? []) } }
    }
    private static func rem(_ m: [String: Any]) async throws -> [String: Any] {
        switch m["op"] as? String {
        case "lists", "items":
            let lists = store.calendars(for: .reminder)
            let open = await fetch(store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil))
            let done = await fetch(store.predicateForCompletedReminders(withCompletionDateStarting: Date().addingTimeInterval(-30 * 86400), ending: nil, calendars: nil))
            return ["lists": lists.map { l in ["id": l.calendarIdentifier, "title": l.title, "color": hex(l.cgColor), "source": l.source.title, "writable": l.allowsContentModifications] },
                    "items": (open + done).map(remInfo), "default": store.defaultCalendarForNewReminders()?.calendarIdentifier ?? ""]
        case "save":
            guard let x = m["r"] as? [String: Any] else { return ["error": "Falta el recordatorio"] }
            let r: EKReminder
            if let id = x["id"] as? String, !id.isEmpty {
                guard let f = store.calendarItem(withIdentifier: id) as? EKReminder else { return ["error": "No encuentro el recordatorio"] }
                r = f
            } else { r = EKReminder(eventStore: store) }
            if let t = x["title"] as? String { r.title = t.isEmpty ? "Recordatorio" : t }
            if x.keys.contains("notes") { r.notes = (x["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            if let lid = x["list"] as? String, let l = store.calendar(withIdentifier: lid) { r.calendar = l }
            if r.calendar == nil { r.calendar = store.defaultCalendarForNewReminders() }
            if let p = x["priority"] as? Int { r.priority = p }
            if x.keys.contains("due") {
                r.alarms = nil
                if let d = date(x["due"]) {
                    let time = x["dueTime"] as? Bool ?? false
                    r.dueDateComponents = Calendar.current.dateComponents(time ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day], from: d)
                    if time { r.addAlarm(EKAlarm(absoluteDate: d)) }
                } else { r.dueDateComponents = nil }
            }
            if let d = x["done"] as? Bool { r.isCompleted = d }
            try store.save(r, commit: true)
            return ["ok": true, "id": r.calendarItemIdentifier]
        case "delete":
            guard let id = m["id"] as? String, let r = store.calendarItem(withIdentifier: id) as? EKReminder else { return ["error": "No encuentro el recordatorio"] }
            try store.remove(r, commit: true)
            return ["ok": true]
        case "saveList":
            let l: EKCalendar
            if let id = m["id"] as? String, !id.isEmpty, let f = store.calendar(withIdentifier: id) { l = f }
            else {
                l = EKCalendar(for: .reminder, eventStore: store)
                guard let src = store.defaultCalendarForNewReminders()?.source else { return ["error": "No hay cuenta de recordatorios"] }
                l.source = src
            }
            if let t = m["title"] as? String, !t.isEmpty { l.title = t }
            if let c = m["color"] as? String, c.count == 7, let v = Int(c.dropFirst(), radix: 16) {
                l.cgColor = UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1).cgColor
            }
            try store.saveCalendar(l, commit: true)
            return ["ok": true, "id": l.calendarIdentifier]
        case "deleteList":
            guard let id = m["id"] as? String, let l = store.calendar(withIdentifier: id) else { return ["error": "No encuentro la lista"] }
            try store.removeCalendar(l, commit: true)
            return ["ok": true]
        default: return ["error": "op desconocida"]
        }
    }
}


/// The bank's own website, inside the app. When the bank sends you back to ATRIO's return address we stop there
/// and hand that address (with its one-time code) to the page; nothing is typed or stored by ATRIO.
final class AuthSheet: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let url: URL, prefix: String, done: ([String: Any]) -> Void
    private var replied = false
    private let web: WKWebView = { let c = WKWebViewConfiguration(); c.websiteDataStore = .nonPersistent(); return WKWebView(frame: .zero, configuration: c) }()
    private let bar = UIProgressView(progressViewStyle: .bar)
    private var obs: NSKeyValueObservation?
    init(url: URL, prefix: String, done: @escaping ([String: Any]) -> Void) { self.url = url; self.prefix = prefix; self.done = done; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = url.host ?? "Banco"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish(["error": "Cancelado"]) })
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "lock.fill"), style: .plain, target: nil, action: nil)
        web.navigationDelegate = self; web.uiDelegate = self
        web.translatesAutoresizingMaskIntoConstraints = false; bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web); view.addSubview(bar)
        NSLayoutConstraint.activate([web.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), web.bottomAnchor.constraint(equalTo: view.bottomAnchor), web.leadingAnchor.constraint(equalTo: view.leadingAnchor), web.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                                     bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor), bar.leadingAnchor.constraint(equalTo: view.leadingAnchor), bar.trailingAnchor.constraint(equalTo: view.trailingAnchor)])
        obs = web.observe(\.estimatedProgress) { [weak self] w, _ in self?.bar.progress = Float(w.estimatedProgress); self?.bar.isHidden = w.estimatedProgress >= 1; self?.title = w.url?.host ?? self?.title }
        web.load(URLRequest(url: url))
    }
    override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); if !replied { replied = true; done(["error": "Cancelado"]) } }
    private func finish(_ r: [String: Any]) { if !replied { replied = true; done(r) }; dismiss(animated: true) }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = action.request.url?.absoluteString, u.hasPrefix(prefix) { decisionHandler(.cancel); UINotificationFeedbackGenerator().notificationOccurred(.success); finish(["url": u]); return }
        if let s = action.request.url?.scheme, !["https", "http", "about", "blob", "data"].contains(s) { decisionHandler(.cancel); return }   // no jumping into other apps mid-login
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, let u = action.request.url { webView.load(URLRequest(url: u)) }   // pop-ups open in the same sheet
        return nil
    }
}

/// iOS video player that tells the page where you stopped, so "seguir viendo" works. Picture in picture keeps playing.
final class FilmPlayer: AVPlayerViewController, AVPlayerViewControllerDelegate {
    var onClose: ((Double, Double) -> Void)?
    private var pip = false
    override func viewDidLoad() { super.viewDidLoad(); delegate = self }
    private func report() {
        guard let p = player, let cb = onClose else { return }
        onClose = nil
        let pos = p.currentTime().seconds, dur = p.currentItem?.duration.seconds ?? 0
        p.pause()
        cb(pos.isFinite ? pos : 0, dur.isFinite ? dur : 0)
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !pip && (isBeingDismissed || presentingViewController == nil) { report() }
    }
    func playerViewControllerWillStartPictureInPicture(_ c: AVPlayerViewController) { pip = true }
    func playerViewControllerDidStopPictureInPicture(_ c: AVPlayerViewController) { pip = false; if presentingViewController == nil { report() } }
    func playerViewController(_ c: AVPlayerViewController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let n = top?.presentedViewController { top = n }
        if let top, top !== self { top.present(self, animated: true) { done(true) } } else { done(true) }
    }
}

// ═══ Dynamic Island ══════════════════════════════════════════════════════════════
// In-app messages grow out of the real island: a pure-black shape in its own window above the status bar, so the
// clock and battery never sit on top of it. iOS hides an app's own Live Activities while the app is open, so
// this is what the island shows while you are in ATRIO; jobs that keep running after you leave use LiveCenter.

final class IslandModel: ObservableObject {
    @Published var text = ""
    @Published var kind = "ok"        // ok | err | busy
    @Published var expanded = false
    var screenW: CGFloat = 393
    var hasIsland = true
    var islandY: CGFloat = 11
}

final class IslandHost: UIHostingController<IslandView> {
    override var prefersStatusBarHidden: Bool { false }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}

@MainActor
final class IslandPill {
    static let shared = IslandPill()
    private var window: UIWindow?
    private let model = IslandModel()
    private var hideTask: Task<Void, Never>?

    func show(text: String, kind: String) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let main = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
        let top = main?.safeAreaInsets.top ?? 0
        model.screenW = main?.bounds.width ?? 393
        model.hasIsland = top >= 59                  // Dynamic Island phones: 59 pt (14/15 Pro), 62 pt (16/17 Pro)
        model.islandY = model.hasIsland ? max(11, top - 48) : top + 4
        if window == nil {
            let w = UIWindow(windowScene: scene)
            w.windowLevel = .statusBar + 1
            w.backgroundColor = .clear
            w.isUserInteractionEnabled = false       // touches pass straight through to the hub page
            let host = IslandHost(rootView: IslandView(model: model))
            host.view.backgroundColor = .clear
            w.rootViewController = host
            window = w
        }
        window?.isHidden = false
        let again = model.expanded
        if again { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.text = text; model.kind = kind } }
        else { model.text = text; model.kind = kind
            DispatchQueue.main.async { withAnimation(.spring(response: 0.44, dampingFraction: 0.74)) { self.model.expanded = true } } }
        hideTask?.cancel()
        let hold: Double = kind == "err" ? 3.4 : kind == "busy" ? 5 : 2.3
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(hold * 1e9)); guard let self, !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.92)) { self.model.expanded = false }
            try? await Task.sleep(nanoseconds: 450_000_000); guard !Task.isCancelled else { return }
            self.window?.isHidden = true
        }
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    private let islandW: CGFloat = 125, islandH: CGFloat = 37

    var body: some View {
        let m = model
        let textW = (m.text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]).width
        let compact = m.hasIsland && textW <= 98
        let full = m.screenW - 20
        let lines: CGFloat = textW > full - 44 ? 2 : 1
        let size: CGSize = {
            if !m.expanded { return m.hasIsland ? CGSize(width: islandW, height: islandH) : CGSize(width: 44, height: 30) }
            if compact { return CGSize(width: islandW + 2 * (max(textW, 30) + 26), height: islandH + 2) }
            if m.hasIsland { return CGSize(width: full, height: islandH + 10 + 20 * lines + 16) }
            return CGSize(width: min(full, textW + 74), height: 46)
        }()
        let radius = min(size.height / 2, m.expanded && !compact ? 36 : size.height / 2)

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.black)
            Group {
                if compact {
                    HStack(spacing: 0) {
                        badge.padding(.leading, 12)
                        Spacer(minLength: islandW + 8)
                        Text(m.text).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize().padding(.trailing, 16)
                    }
                    .frame(width: size.width, height: size.height)
                } else if m.hasIsland {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack { badge; Spacer(); Text("ATRIO").font(.system(size: 12, weight: .bold)).tracking(1.2).foregroundStyle(.white.opacity(0.45)) }
                            .frame(height: islandH - 6).padding(.top, 6)
                        Text(m.text).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 20)
                    .frame(width: size.width, alignment: .leading)
                } else {
                    HStack(spacing: 10) { badge; Text(m.text).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1) }
                        .padding(.horizontal, 14).frame(width: size.width, height: size.height, alignment: .leading)
                }
            }
            .opacity(m.expanded ? 1 : 0)
            .scaleEffect(m.expanded ? 1 : 0.85, anchor: .top)
            .blur(radius: m.expanded ? 0 : 4)
            .animation(m.expanded ? .spring(response: 0.4, dampingFraction: 0.8).delay(0.1) : .easeOut(duration: 0.12), value: m.expanded)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .position(x: m.screenW / 2, y: m.islandY + size.height / 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }

    @ViewBuilder private var badge: some View {
        switch model.kind {
        case "busy":
            ProgressView().tint(.white).scaleEffect(0.8).frame(width: 24, height: 24)
        case "err":
            Image(systemName: "exclamationmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(Circle().fill(Color(red: 1, green: 0.27, blue: 0.23)))
        default:
            Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(.black)
                .frame(width: 24, height: 24).background(Circle().fill(Color(red: 0.2, green: 0.84, blue: 0.4)))
        }
    }
}

/// Live Activities for hub jobs that keep going after you leave the app (a clip on the PC, the coach, a bank sync).
@MainActor
enum LiveCenter {
    static func handle(_ m: [String: Any], hub: String) {
        guard let id = m["id"] as? String, !id.isEmpty else { return }
        let action = m["action"] as? String ?? "update"
        let existing = Activity<OrigenActivityAttributes>.activities.first { $0.attributes.key == id && $0.activityState == .active }
        let prev = existing?.content.state
        var st = OrigenActivityAttributes.ContentState(
            title: (m["title"] as? String) ?? prev?.title ?? "ATRIO",
            sub: (m["sub"] as? String) ?? prev?.sub,
            symbol: (m["symbol"] as? String) ?? prev?.symbol ?? "sparkles",
            progress: (m["progress"] as? NSNumber)?.doubleValue,
            started: action == "start" ? Date() : (prev?.started ?? Date()),
            timer: (m["timer"] as? Bool) ?? prev?.timer ?? false,
            state: (m["state"] as? String) ?? (action == "end" ? "done" : "run"))
        if UIImage(systemName: st.symbol) == nil { st.symbol = "sparkles" }
        if action == "end" {
            guard let a = existing else { return }
            let linger = (m["linger"] as? NSNumber)?.doubleValue ?? 8
            let content = ActivityContent(state: st, staleDate: nil)
            Task { await a.end(content, dismissalPolicy: .after(Date().addingTimeInterval(max(2, linger)))) }
            return
        }
        let content = ActivityContent(state: st, staleDate: Date().addingTimeInterval(20 * 60))
        if let a = existing { if prev != st { Task { await a.update(content) } }; return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        _ = try? Activity.request(attributes: OrigenActivityAttributes(hub: hub, key: id), content: content, pushType: nil)
    }

    /// Jobs the app never heard finish (it was closed) do not hang around for hours.
    static func cleanup() {
        for a in Activity<OrigenActivityAttributes>.activities where a.content.state.started < Date().addingTimeInterval(-3 * 3600) {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
