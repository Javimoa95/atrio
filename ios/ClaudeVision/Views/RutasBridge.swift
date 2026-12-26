import SwiftUI
import Combine
import CoreLocation

// Rutas lives in the Ocio hub page. This file is the glue: the page asks for the recorder state and sends
// start / stop / open… here, and the app pushes the state back (window.onRide). The GPS recorder, the riding
// map, the end-of-ride summary and the share card stay native.

extension Color {
    static let ocioBG = Color(red: 0.11, green: 0.035, blue: 0.086)
    static let ocioAccent = Color(red: 1, green: 122 / 255, blue: 184 / 255)
    static let ocioAccent2 = Color(red: 1, green: 79 / 255, blue: 139 / 255)
    static let ocioText = Color(red: 1, green: 0.94, blue: 0.97)
    static let ocioDim = Color(red: 1, green: 0.94, blue: 0.97).opacity(0.58)
    static let ocioInk = Color(red: 42 / 255, green: 6 / 255, blue: 24 / 255)
    static let ocioCard = Color(red: 0.23, green: 0.07, blue: 0.17)
}

/// Same backdrop as the Ocio page: deep plum with pink, coral and violet glows.
struct OcioBackground: View {
    var body: some View {
        ZStack {
            Color.ocioBG
            RadialGradient(colors: [Color(red: 0.76, green: 0.09, blue: 0.36).opacity(0.6), .clear], center: UnitPoint(x: 0.15, y: 0.0), startRadius: 0, endRadius: 460)
            RadialGradient(colors: [Color(red: 1, green: 0.43, blue: 0.23).opacity(0.32), .clear], center: UnitPoint(x: 0.95, y: 0.4), startRadius: 0, endRadius: 380)
            RadialGradient(colors: [Color(red: 0.56, green: 0.14, blue: 0.67).opacity(0.35), .clear], center: UnitPoint(x: 0.1, y: 1.0), startRadius: 0, endRadius: 440)
        }
        .ignoresSafeArea()
    }
}

@MainActor enum RideBridge {
    static func handle(_ action: String, _ m: [String: Any]) {
        let rec = RideRecorder.shared
        switch action {
        case "start":
            rec.start(mode: (m["mode"] as? String) == "car" ? "car" : "moto")
            HubRouter.shared.native = .init(id: "ridelive")
        case "open":
            if rec.ride != nil { HubRouter.shared.native = .init(id: "ridelive") }
        case "stop": rec.stop()
        case "auto": if let on = m["on"] as? Bool { rec.autoDetect = on }
        case "retry": Task { await rec.retryPending() }
        case "perm": rec.askPermission()
        case "card":
            if let id = m["id"] as? String, id.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil {
                HubRouter.shared.sheet = .init(id: "card:" + id)
            }
        default: break
        }
    }

    static func state() -> [String: Any] {
        let rec = RideRecorder.shared
        var s: [String: Any] = ["perm": perm(rec.auth), "pending": rec.pending, "autoDetect": rec.autoDetect, "carPlay": rec.carPlay]
        if let r = rec.ride {
            var o: [String: Any] = ["mode": r.mode, "auto": r.auto, "start": r.start, "dist": r.dist, "speed": rec.speed, "maxSpd": r.maxSpd, "live": r.live != nil]
            if let v = rec.vsBest { o["vs"] = v }
            s["rec"] = o
        } else {
            s["rec"] = NSNull()
        }
        return s
    }

    private static func perm(_ a: CLAuthorizationStatus) -> String {
        switch a {
        case .authorizedAlways: return "always"
        case .authorizedWhenInUse: return "inuse"
        case .denied, .restricted: return "denied"
        default: return "unknown"
        }
    }

    /// Opens Ocio › Rutas (from a notification or the CarPlay auto-start), optionally straight onto the riding map.
    static func openRutas(live: Bool) {
        _ = HubRouter.shared.handle(URL(string: "origen://hub/ocio/rutas")!)
        if live { Task { try? await Task.sleep(for: .milliseconds(900)); if RideRecorder.shared.ride != nil { HubRouter.shared.native = .init(id: "ridelive") } } }
    }
}

/// The share card for a saved ride, opened from the ride's page in Ocio.
struct RideCardScreen: View {
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var j: JSON?
    @State private var err: String?

    var body: some View {
        Group {
            if let j {
                let r = j["ride"], pts = RideTrack(json: j["points"])
                ShareCardView(track: pts.coords.count > 1 ? pts : RideTrack(poly: r["poly"]), dist: r["dist"].double ?? 0, dur: r["dur"].double ?? 0,
                              mode: r["mode"].string ?? "moto", title: r["name"].string ?? "")
            } else {
                VStack(spacing: 14) {
                    if let err {
                        Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(Color.ocioDim)
                        Text(err).foregroundStyle(Color.ocioText).multilineTextAlignment(.center)
                        Button("Cerrar") { dismiss() }.tint(.ocioAccent)
                    } else {
                        ProgressView().tint(.ocioAccent)
                    }
                }
                .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(OcioBackground())
        .task {
            do { j = try await RutasAPI.call("/rides/\(id)") } catch { err = "No pude cargar la ruta: \(error.localizedDescription)" }
        }
    }
}
