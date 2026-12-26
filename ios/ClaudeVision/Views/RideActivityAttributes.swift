import Foundation
import ActivityKit

/// Shared by the app and the RutasWidget extension (Live Activity on the Lock Screen, Dynamic Island and CarPlay).
struct RideActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var started: Date
        var dist: Double        // metres
        var speed: Double       // m/s
        var vsBest: Double?     // seconds (+ slower than your best)
        var sharing: String?    // "Laura, Ana" while the live link is on
        var mode: String        // car | moto
        var ended: Bool = false
    }
    var mode: String
}

/// Shared by the app and the widget extension: any ATRIO hub job shown in the Dynamic Island and on the Lock Screen
/// (a clip being edited on the PC, the coach thinking, a bank sync…). The page drives it through the "live" bridge message.
struct OrigenActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var sub: String?
        var symbol: String          // SF Symbol name
        var progress: Double?       // 0…1 when known
        var started: Date           // for the elapsed timer
        var timer: Bool = false     // show the elapsed time
        var state: String = "run"   // run | done | err
    }
    var hub: String                 // sistemas | trabajo | banca | ocio (sets the colour)
    var key: String                 // the page id of this job
}
