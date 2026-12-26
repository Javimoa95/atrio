import WidgetKit
import SwiftUI
import ActivityKit

// Live Activity for a ride: Lock Screen, Dynamic Island, and (iOS 26) the CarPlay dashboard via the small family.

private let orange = Color(red: 1, green: 122/255, blue: 48/255)
private let cream = Color(red: 1, green: 230/255, blue: 216/255)
private let okGreen = Color(red: 125/255, green: 1, blue: 154/255)

private func icon(_ mode: String) -> String {
    if mode == "car" { return "car.fill" }
    return UIImage(systemName: "motorcycle") != nil ? "motorcycle" : "bicycle"
}
private func km(_ m: Double) -> String { String(format: "%.1f", m / 1000).replacingOccurrences(of: ".", with: ",") + " km" }
private func kmh(_ v: Double) -> String { "\(Int((v * 3.6).rounded()))" }
private func delta(_ s: Double) -> String {
    let t = Int(abs(s).rounded()); return (s >= 0 ? "+" : "−") + String(format: "%d:%02d", t / 60, t % 60)
}

@main
struct RutasWidgetBundle: WidgetBundle {
    var body: some Widget { DiaWidget(); LatasWidget(); RideLiveActivity(); OrigenLiveActivity() }
}

struct RideLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RideActivityAttributes.self) { ctx in
            LockScreenRide(s: ctx.state)
                .activityBackgroundTint(Color.black.opacity(0.82))
                .activitySystemActionForegroundColor(orange)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label { Elapsed(s: s).font(.title3.weight(.semibold).monospacedDigit()) } icon: { Image(systemName: icon(s.mode)).foregroundStyle(orange) }
                        .foregroundStyle(cream)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(kmh(s.speed)).font(.title2.weight(.bold).monospacedDigit())
                        Text("km/h").font(.caption2)
                    }
                    .foregroundStyle(cream)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(km(s.dist)).font(.headline.monospacedDigit()).foregroundStyle(cream)
                        if let v = s.vsBest { Text(delta(v) + " vs mejor").font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(v <= 0 ? okGreen : .red) }
                        Spacer()
                        if let sh = s.sharing { Label(sh, systemImage: "dot.radiowaves.left.and.right").font(.caption).foregroundStyle(okGreen).lineLimit(1) }
                    }
                }
            } compactLeading: {
                Image(systemName: icon(s.mode)).foregroundStyle(orange)
            } compactTrailing: {
                Text(km(s.dist)).font(.caption.monospacedDigit()).foregroundStyle(cream)
            } minimal: {
                Image(systemName: icon(s.mode)).foregroundStyle(orange)
            }
            .keylineTint(orange)
        }
        .supplementalActivityFamilies([.small, .medium])
    }
}

struct Elapsed: View {
    let s: RideActivityAttributes.ContentState
    var body: some View {
        if s.ended { Text("Terminada") }
        else { Text(timerInterval: s.started...Date.distantFuture, countsDown: false) }
    }
}

struct LockScreenRide: View {
    let s: RideActivityAttributes.ContentState
    @Environment(\.activityFamily) private var family
    var body: some View {
        if family == .small {
            // Apple Watch Smart Stack / CarPlay dashboard
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) { Image(systemName: icon(s.mode)).foregroundStyle(orange); Elapsed(s: s).monospacedDigit() }
                    .font(.headline)
                Text("\(km(s.dist)) · \(kmh(s.speed)) km/h").font(.caption.monospacedDigit())
                if let v = s.vsBest { Text(delta(v)).font(.caption.weight(.bold)).foregroundStyle(v <= 0 ? okGreen : .red) }
            }
            .foregroundStyle(cream)
        } else {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(orange.opacity(0.2))
                    Image(systemName: icon(s.mode)).font(.title2).foregroundStyle(orange)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Elapsed(s: s).font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
                    HStack(spacing: 10) {
                        Text(km(s.dist)).font(.subheadline.weight(.semibold).monospacedDigit())
                        if let v = s.vsBest { Text(delta(v) + " vs mejor").font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(v <= 0 ? okGreen : .red) }
                    }
                    if let sh = s.sharing { Label("Compartiendo con \(sh)", systemImage: "dot.radiowaves.left.and.right").font(.caption).foregroundStyle(okGreen).lineLimit(1) }
                }
                Spacer()
                VStack(spacing: 0) {
                    Text(kmh(s.speed)).font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    Text("km/h").font(.caption2)
                }
            }
            .foregroundStyle(cream)
            .padding(16)
        }
    }
}

// ── ATRIO hub jobs (clip editing, coach, bank sync…) ─────────────────────────
private func hubTint(_ hub: String) -> Color {
    switch hub {
    case "trabajo": return Color(red: 127/255, green: 184/255, blue: 1)
    case "banca": return Color(red: 111/255, green: 240/255, blue: 196/255)
    case "ocio": return Color(red: 1, green: 122/255, blue: 184/255)
    default: return Color(red: 1, green: 180/255, blue: 94/255)
    }
}
private let errRed = Color(red: 1, green: 110/255, blue: 100/255)
private func jobTint(_ a: OrigenActivityAttributes, _ s: OrigenActivityAttributes.ContentState) -> Color {
    s.state == "done" ? okGreen : s.state == "err" ? errRed : hubTint(a.hub)
}
private func jobSymbol(_ s: OrigenActivityAttributes.ContentState) -> String {
    s.state == "done" ? "checkmark" : s.state == "err" ? "exclamationmark" : s.symbol
}

/// A small ring: progress when known, a spinning arc while working without a figure, a full ring when finished.
struct JobRing: View {
    let s: OrigenActivityAttributes.ContentState
    let tint: Color
    var size: CGFloat = 18
    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.25), lineWidth: 2.6)
            if s.state != "run" {
                Circle().stroke(tint, lineWidth: 2.6)
                Image(systemName: jobSymbol(s)).font(.system(size: size * 0.48, weight: .heavy)).foregroundStyle(tint)
            } else if let p = s.progress {
                Circle().trim(from: 0, to: max(0.04, min(1, p))).stroke(tint, style: StrokeStyle(lineWidth: 2.6, lineCap: .round)).rotationEffect(.degrees(-90))
            } else {
                Image(systemName: s.symbol).font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(tint)
            }
        }
        .frame(width: size, height: size)
    }
}

struct JobDetail: View {
    let s: OrigenActivityAttributes.ContentState
    var body: some View {
        if s.state == "run", let p = s.progress { Text("\(Int((p * 100).rounded()))%").monospacedDigit() }
        else if s.state == "run", s.timer { Text(timerInterval: s.started...Date.distantFuture, countsDown: false).monospacedDigit() }
        else { Text(s.state == "done" ? "Listo" : s.state == "err" ? "Error" : "") }
    }
}

struct OrigenLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OrigenActivityAttributes.self) { ctx in
            OrigenLockScreen(a: ctx.attributes, s: ctx.state, stale: ctx.isStale)
                .activityBackgroundTint(Color.black.opacity(0.82))
                .activitySystemActionForegroundColor(hubTint(ctx.attributes.hub))
        } dynamicIsland: { ctx in
            let a = ctx.attributes, s = ctx.state, tint = jobTint(a, s)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ZStack {
                        Circle().fill(tint.opacity(0.2))
                        Image(systemName: jobSymbol(s)).font(.title3.weight(.semibold)).foregroundStyle(tint)
                    }
                    .frame(width: 44, height: 44)
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    JobDetail(s: s).font(.title3.weight(.semibold)).foregroundStyle(tint).frame(maxWidth: 90, alignment: .trailing).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.title).font(.headline).lineLimit(1).foregroundStyle(.white)
                        if let sub = s.sub { Text(ctx.isStale && s.state == "run" ? "Abre ATRIO para ver cómo va" : sub).font(.subheadline).lineLimit(1).foregroundStyle(.white.opacity(0.7)) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if s.state == "run", let p = s.progress {
                        ProgressView(value: max(0.02, min(1, p))).tint(tint).padding(.horizontal, 6).padding(.top, 4)
                    }
                }
            } compactLeading: {
                Image(systemName: jobSymbol(s)).font(.system(size: 13, weight: .bold)).foregroundStyle(tint).padding(.leading, 2)
            } compactTrailing: {
                if s.state == "run", s.progress == nil, s.timer {
                    Text(timerInterval: s.started...Date.distantFuture, countsDown: false)
                        .font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(tint).frame(maxWidth: 40)
                } else {
                    JobRing(s: s, tint: tint, size: 18)
                }
            } minimal: {
                JobRing(s: s, tint: tint, size: 18)
            }
            .keylineTint(tint)
        }
        .supplementalActivityFamilies([.small, .medium])
    }
}

struct OrigenLockScreen: View {
    let a: OrigenActivityAttributes
    let s: OrigenActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.activityFamily) private var family
    var body: some View {
        let tint = jobTint(a, s)
        if family == .small {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) { Image(systemName: jobSymbol(s)).foregroundStyle(tint); Text(s.title).lineLimit(1) }.font(.headline)
                HStack { Text(s.sub ?? "").lineLimit(1); Spacer(); JobDetail(s: s).foregroundStyle(tint) }.font(.caption)
            }
            .foregroundStyle(.white)
        } else {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(tint.opacity(0.2))
                    Image(systemName: jobSymbol(s)).font(.title2.weight(.semibold)).foregroundStyle(tint)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(s.title).font(.headline).lineLimit(1)
                        Spacer()
                        JobDetail(s: s).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                    }
                    Text(stale && s.state == "run" ? "Abre ATRIO para ver cómo va" : (s.sub ?? "")).font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    if s.state == "run", let p = s.progress { ProgressView(value: max(0.02, min(1, p))).tint(tint) }
                }
            }
            .foregroundStyle(.white)
            .padding(16)
        }
    }
}
