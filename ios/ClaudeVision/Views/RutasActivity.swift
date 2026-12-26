import Foundation
import ActivityKit

/// App side of the ride Live Activity. Harmless if the widget extension isn't installed.
@MainActor
enum RideActivityBridge {
    private static var current: Activity<RideActivityAttributes>?

    private static func state(_ r: RideDraft, speed: Double, vsBest: Double?, ended: Bool = false) -> RideActivityAttributes.ContentState {
        let sharing: String? = r.live.map { $0.names.isEmpty ? "Enlace activo" : $0.names.joined(separator: ", ") }
        return .init(started: Date(timeIntervalSince1970: r.start / 1000), dist: r.dist, speed: speed, vsBest: vsBest, sharing: sharing, mode: r.mode, ended: ended)
    }

    static func start(_ r: RideDraft) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        for a in Activity<RideActivityAttributes>.activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
        current = try? Activity.request(attributes: RideActivityAttributes(mode: r.mode),
                                        content: .init(state: state(r, speed: 0, vsBest: nil), staleDate: nil))
    }

    static func update(_ r: RideDraft, speed: Double, vsBest: Double?) {
        guard let a = current ?? Activity<RideActivityAttributes>.activities.first else { return }
        current = a
        Task { await a.update(.init(state: state(r, speed: speed, vsBest: vsBest), staleDate: Date().addingTimeInterval(120))) }
    }

    static func end(_ r: RideDraft) {
        let all = Activity<RideActivityAttributes>.activities
        let s = state(r, speed: 0, vsBest: nil, ended: true)
        for a in all { Task { await a.end(.init(state: s, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(15 * 60))) } }
        current = nil
    }
}
