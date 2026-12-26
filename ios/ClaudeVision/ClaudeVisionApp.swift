import SwiftUI
import MWDATCore
import WidgetKit
import EventKit

@main
struct ClaudeVisionApp: App {
    init() {
        // Rutas: resumes an unfinished ride, watches for CarPlay, retries uploads (also on background relaunch)
        Task { @MainActor in RideRecorder.shared.boot(); LataStore.shared.boot(); PhoneStore.shared.boot() }
        do {
            try Wearables.configure()
            NSLog("%@", "[App] DAT SDK configured")
        } catch {
            NSLog("%@", "[App] DAT SDK configuration failed: \(error)")
        }
    }

    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            LinkGate()
                // «Mi día» widget: refresh it when the calendar or reminders change, and when the app opens or closes
                .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged).debounce(for: .seconds(1), scheduler: RunLoop.main)) { _ in WidgetCenter.shared.reloadTimelines(ofKind: "OrigenDia") }
                .onChange(of: phase) { _, p in if p != .inactive { WidgetCenter.shared.reloadTimelines(ofKind: "OrigenDia") } }
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    // origen://pair?c=<code>&h=<jarvis host> links this app with the PC (from the QR page)
                    if url.scheme == "origen" {
                        // origen://hub/<name>[/<page>]: the home-screen icons for the 4 hubs
                        if HubRouter.shared.handle(url) { return }
                        if let p = Pairing.parse(url.absoluteString) {
                            Task {
                                if let err = await Pairing.redeem(code: p.code, jarvisHost: p.host) {
                                    NotificationCenter.default.post(name: .origenPairFailed, object: err)
                                }
                            }
                        }
                        return
                    }
                    // Handle Meta AI callback after registration/permission
                    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                          components.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true
                    else {
                        return // Not a DAT SDK callback
                    }

                    NSLog("%@", "[App] Received DAT SDK callback: \(url)")
                    Task {
                        do {
                            _ = try await Wearables.shared.handleUrl(url)
                            NSLog("%@", "[App] DAT SDK URL handled successfully")
                        } catch {
                            NSLog("%@", "[App] DAT SDK URL error: \(error)")
                        }
                    }
                }
        }
        .backgroundTask(.appRefresh(LataStore.bgId)) {   // iOS wakes the app for a moment: send the cans that are still waiting
            await PhoneStore.shared.sync()
            await LataStore.shared.sync()
            await LataStore.shared.plan()
        }
    }
}
