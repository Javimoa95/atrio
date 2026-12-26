import SwiftUI
import MapKit
import CoreLocation

// The Rutas start screen, history and stats are in the Ocio hub page now (RutasBridge.swift).

struct RideIDRef: Identifiable, Equatable { let id: String }

struct RBanner: View {
    let icon: String, text: String, action: String
    let run: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.yellow)
            Text(text).font(.footnote).foregroundStyle(Color.ocioText)
            Spacer(minLength: 4)
            Button(action) { run() }.font(.footnote.weight(.bold))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.yellow.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.yellow.opacity(0.35)))
    }
}

struct RStat: View {
    let label: String, value: String, icon: String
    var tint: Color = .ocioAccent
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label.uppercased(), systemImage: icon).font(.system(size: 9, weight: .bold)).tracking(0.6).foregroundStyle(Color.ocioDim).lineLimit(1)
            Text(value).font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(Color.ocioText)
                .minimumScaleFactor(0.6).lineLimit(1).contentTransition(.numericText())
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.ocioCard.opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(tint.opacity(0.18)))
    }
}

/// Floating "recording" pill shown on every other tab.
struct RecordingPill: View {
    @ObservedObject private var rec = RideRecorder.shared
    @State private var open = false
    @State private var blink = false
    var body: some View {
        if let r = rec.ride {
            Button { open = true } label: {
                HStack(spacing: 8) {
                    Circle().fill(Color.red).frame(width: 8, height: 8).opacity(blink ? 1 : 0.3)
                    Image(systemName: rModeIcon(r.mode)).font(.caption)
                    Text("\(rFmtDur(rec.now.timeIntervalSince1970 - r.start / 1000)) · \(rFmtKm(r.dist))").font(.caption.weight(.semibold).monospacedDigit()).contentTransition(.numericText())
                    if r.live != nil { Image(systemName: "dot.radiowaves.left.and.right").font(.caption).foregroundStyle(Color.origenOK) }
                }
                .foregroundStyle(Color.ocioText)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Capsule().fill(.ultraThinMaterial)).overlay(Capsule().strokeBorder(Color.red.opacity(0.45)))
                .shadow(color: .black.opacity(0.4), radius: 8)
            }
            .buttonStyle(PressStyle())
            .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { blink = true } }
            .fullScreenCover(isPresented: $open) { RideLiveView() }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - During the ride

struct RideLiveView: View {
    @ObservedObject private var rec = RideRecorder.shared
    @Environment(\.dismiss) private var dismiss
    @State private var cam: MapCameraPosition = .userLocation(followsHeading: false, fallback: .automatic)
    @State private var askShare = false
    @State private var hold: CGFloat = 0
    @State private var holding = false
    @State private var confirmStop = false
    @State private var shareMenu = false

    var body: some View {
        ZStack {
            Color.ocioBG.ignoresSafeArea()
            Map(position: $cam) {
                if let r = rec.ride, r.pts.count > 1 {
                    MapPolyline(coordinates: thin(r.coords, 1500))
                        .stroke(Color.ocioAccent, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                }
                UserAnnotation()
            }
            .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
            .mapControls { MapCompass(); MapUserLocationButton(); MapPitchToggle() }
            .environment(\.colorScheme, .dark)
            .ignoresSafeArea()

            VStack(spacing: 10) {
                topBar
                Spacer()
                if let e = rec.liveError { shareFallback(e) }
                panel
            }
            .padding(.horizontal, 14).padding(.bottom, 10)
        }
        .preferredColorScheme(.dark)
        .onAppear { if let r = rec.ride, !r.asked { askShare = true } }
        .onChange(of: rec.ride == nil) { if rec.ride == nil { dismiss() } }
        .sheet(isPresented: $askShare) {
            ShareLiveSheet { via in
                askShare = false
                if let via { Task { await rec.startLive(via: via) } } else { rec.skipShare() }
            }
            .presentationDetents([.height(380)]).presentationBackground(Color.ocioBG).presentationDragIndicator(.visible)
            .interactiveDismissDisabled()
        }
        .confirmationDialog("Compartir tu ubicación en directo", isPresented: $shareMenu, titleVisibility: .visible) {
            Button("WhatsApp") { rec.shareLiveLink(via: .whatsapp) }
            Button("Otras apps") { rec.shareLiveLink(via: .other) }
            Button("Cancelar", role: .cancel) {}
        }
        .confirmationDialog("¿Terminar la ruta?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Terminar y guardar", role: .destructive) { rec.stop() }
            Button("Seguir grabando", role: .cancel) {}
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.headline).foregroundStyle(Color.ocioText)
                    .frame(width: 42, height: 42).background(Circle().fill(.ultraThinMaterial))
            }
            .buttonStyle(PressStyle())
            if let r = rec.ride {
                Menu {
                    Button { rec.setMode("car") } label: { Label("Coche", systemImage: rModeIcon("car")) }
                    Button { rec.setMode("moto") } label: { Label("Moto", systemImage: rModeIcon("moto")) }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Color.red).frame(width: 8, height: 8)
                        Image(systemName: rModeIcon(r.mode)).contentTransition(.symbolEffect(.replace))
                        Text(r.auto ? "\(rModeName(r.mode)) · auto" : rModeName(r.mode)).font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(Color.ocioText)
                    .padding(.horizontal, 12).frame(height: 42).background(Capsule().fill(.ultraThinMaterial))
                }
            }
            Spacer()
            if let l = rec.ride?.live {
                Button { shareMenu = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "dot.radiowaves.left.and.right").symbolEffect(.variableColor.iterative, options: .repeating)
                        Text(l.names.isEmpty ? "Enlace en directo" : "Compartiendo con \(l.names.joined(separator: ", "))").font(.caption.weight(.semibold)).lineLimit(1)
                    }
                    .foregroundStyle(Color.ocioInk)
                    .padding(.horizontal, 12).frame(height: 36).background(Capsule().fill(Color.origenOK))
                }
                .buttonStyle(PressStyle())
                .transition(.scale.combined(with: .opacity))
            } else if rec.liveBusy {
                ProgressView().tint(Color.ocioAccent).frame(width: 42, height: 42).background(Circle().fill(.ultraThinMaterial))
            } else if rec.ride != nil {
                Button { askShare = true } label: {
                    Image(systemName: "location.fill.viewfinder").font(.headline).foregroundStyle(Color.ocioAccent)
                        .frame(width: 42, height: 42).background(Circle().fill(.ultraThinMaterial))
                }
                .buttonStyle(PressStyle())
            }
        }
        .animation(.spring(response: 0.4), value: rec.ride?.live)
    }

    private func shareFallback(_ e: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(Color.yellow)
            Text(e).font(.footnote).foregroundStyle(Color.ocioText)
            Spacer(minLength: 4)
            if rec.ride?.live != nil {
                Button("Compartir enlace") { shareMenu = true }.font(.footnote.weight(.bold))
            } else {
                Button("Reintentar") { askShare = true }.font(.footnote.weight(.bold))
            }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 16).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.yellow.opacity(0.4)))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var panel: some View {
        let r = rec.ride
        let elapsed = r.map { rec.now.timeIntervalSince1970 - $0.start / 1000 } ?? 0
        let avg = elapsed > 0 ? (r?.dist ?? 0) / elapsed : 0
        return VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(rFmtSpd(rec.speed, unit: false)).font(.system(size: 78, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.ocioText).contentTransition(.numericText(value: rec.speed)).animation(.spring(response: 0.4), value: Int(rec.speed * 3.6))
                Text("km/h").font(.title3.weight(.semibold)).foregroundStyle(Color.ocioDim)
                Spacer()
                if let v = rec.vsBest {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(rFmtDelta(v)).font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(v <= 0 ? Color.origenOK : Color.red).contentTransition(.numericText())
                        Text("vs tu mejor").font(.caption2).foregroundStyle(Color.ocioDim)
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }
            HStack(spacing: 8) {
                big("Tiempo", rFmtDur(elapsed))
                big("Distancia", rFmtKm(r?.dist ?? 0))
            }
            HStack(spacing: 8) {
                small("Media", rFmtSpd(avg))
                small("Máxima", rFmtSpd(r?.maxSpd ?? 0))
                small("En marcha", rFmtDur(r?.moving ?? 0))
            }
            stopButton
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 28).fill(.ultraThinMaterial))
        .background(RoundedRectangle(cornerRadius: 28).fill(Color.ocioBG.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(LinearGradient(colors: [Color.ocioAccent.opacity(0.45), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
        .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(Color.ocioAccent.opacity(0.25)))
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: rec.vsBest == nil)
    }

    private func big(_ l: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(l.uppercased()).font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(Color.ocioDim)
            Text(v).font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(Color.ocioText).contentTransition(.numericText()).minimumScaleFactor(0.6).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func small(_ l: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(l.uppercased()).font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(Color.ocioDim)
            Text(v).font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(Color.ocioText).contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Hold to stop (or tap → confirm), so a bump never ends a ride.
    private var stopButton: some View {
        ZStack {
            Capsule().fill(Color.red.opacity(0.22))
            GeometryReader { g in Capsule().fill(Color.red).frame(width: g.size.width * hold) }
            Label(holding ? "Mantén para terminar" : "Terminar", systemImage: "stop.fill").font(.headline).foregroundStyle(Color.ocioText)
        }
        .frame(height: 54)
        .clipShape(Capsule())
        .contentShape(Capsule())
        .onTapGesture { Haptics.warning(); confirmStop = true }
        .onLongPressGesture(minimumDuration: 1.0, maximumDistance: 40) {
            holding = false
            rec.stop()
        } onPressingChanged: { p in
            holding = p
            if p { Haptics.soft(); withAnimation(.linear(duration: 1.0)) { hold = 1 } } else { withAnimation(.spring) { hold = 0 } }
        }
    }
}

/// Every n-th coordinate so huge tracks stay smooth to draw.
func thin(_ c: [CLLocationCoordinate2D], _ maxN: Int) -> [CLLocationCoordinate2D] {
    guard c.count > maxN else { return c }
    let step = Double(c.count) / Double(maxN)
    var out = stride(from: 0.0, to: Double(c.count), by: step).map { c[Int($0)] }
    if let l = c.last { out.append(l) }
    return out
}

// MARK: - "¿Compartir tu ubicación en directo?"

struct ShareLiveSheet: View {
    let done: (LiveVia?) -> Void
    private let waGreen = Color(red: 0.15, green: 0.83, blue: 0.4)

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                Image(systemName: "location.fill.viewfinder").font(.system(size: 36)).foregroundStyle(Color.ocioAccent).symbolEffect(.pulse, options: .repeating)
                Text("¿Compartir tu ubicación en directo?").font(.title3.weight(.semibold)).foregroundStyle(Color.ocioText).multilineTextAlignment(.center)
                Text("Se abre WhatsApp con el mensaje listo: eliges tú los chats y le das a enviar. El enlace deja de funcionar cuando llegues.")
                    .font(.footnote).foregroundStyle(Color.ocioDim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 20)
            VStack(spacing: 10) {
                Button { done(.whatsapp) } label: {
                    Label("Compartir por WhatsApp", systemImage: "bubble.left.and.bubble.right.fill").font(.headline).foregroundStyle(Color.ocioInk)
                        .frame(maxWidth: .infinity, minHeight: 52).background(Capsule().fill(waGreen))
                }
                .buttonStyle(PressStyle())
                Button { done(.other) } label: {
                    Label("Otras apps", systemImage: "square.and.arrow.up").font(.headline).foregroundStyle(Color.ocioText)
                        .frame(maxWidth: .infinity, minHeight: 50).background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(PressStyle())
                Button("No compartir") { done(nil) }.font(.subheadline).foregroundStyle(Color.ocioDim).padding(.top, 2)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 14)
        .tint(Color.ocioAccent)
    }
}

// MARK: - After the ride

struct RideSummaryView: View {
    @ObservedObject private var rec = RideRecorder.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var mode = ""
    @State private var saving = false
    @State private var card = false
    @State private var trophy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                if let f = rec.finished {
                    let r = f.draft
                    let track = RideTrack(points: r.pts)
                    VStack(spacing: 14) {
                        if f.tooShort {
                            OffCard(icon: "hourglass", title: "Ruta demasiado corta", text: "Menos de 100 m: no se ha guardado.")
                        } else {
                            SpeedMap(track: track).frame(height: 300).clipShape(RoundedRectangle(cornerRadius: 22))
                                .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.ocioAccent.opacity(0.2)))
                            compareBanner(f)
                            statsGrid(f)
                            editCard(f)
                            Button { card = true } label: {
                                Label("Tarjeta para compartir", systemImage: "square.and.arrow.up").font(.headline).foregroundStyle(Color.ocioInk)
                                    .frame(maxWidth: .infinity, minHeight: 50).background(Capsule().fill(Color.ocioAccent))
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                    .padding(16)
                    .onAppear { name = r.name ?? f.summary?["name"].string ?? ""; mode = r.mode }
                    .sheet(isPresented: $card) {
                        ShareCardView(track: track, dist: f.summary?["dist"].double ?? r.dist, dur: f.summary?["dur"].double ?? r.elapsed, mode: mode, title: name)
                            .presentationBackground(Color.ocioBG)
                    }
                }
            }
            .background(OcioBackground())
            .navigationTitle("Ruta terminada").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } } }
        }
        .tint(Color.ocioAccent)
    }

    @ViewBuilder private func compareBanner(_ f: FinishedRide) -> some View {
        if let c = f.compare {
            let rank = c["rank"].int ?? 0, times = c["times"].int ?? 0
            let best = rank == 1
            HStack(spacing: 12) {
                Image(systemName: best ? "trophy.fill" : "stopwatch.fill").font(.system(size: 30)).foregroundStyle(best ? Color.yellow : Color.ocioAccent)
                    .scaleEffect(trophy ? 1.1 : 0.85).rotationEffect(.degrees(trophy && best ? -8 : 0))
                VStack(alignment: .leading, spacing: 3) {
                    Text(best ? (times > 1 ? "¡Nuevo récord!" : "Primera vez por aquí") : "\(rFmtDelta(c["deltaBest"].double ?? 0)) vs tu mejor")
                        .font(.headline).foregroundStyle(Color.ocioText)
                    Text("\(c["routeName"].string ?? "Ruta") · puesto \(rank) de \(times) · mejor \(rFmtDur(c["best"].double ?? 0)) · media \(rFmtDur(c["avg"].double ?? 0))")
                        .font(.caption).foregroundStyle(Color.ocioDim)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 18).fill((best ? Color.yellow : Color.ocioAccent).opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder((best ? Color.yellow : Color.ocioAccent).opacity(0.4)))
            .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.4).repeatCount(3)) { trophy = true } }
            .transition(.scale.combined(with: .opacity))
        } else if !f.uploaded {
            Label(f.error == nil ? "Subiendo al PC…" : "Guardada en el móvil. Se subirá al PC en cuanto haya conexión.", systemImage: f.error == nil ? "icloud.and.arrow.up" : "externaldrive.badge.checkmark")
                .font(.footnote).foregroundStyle(Color.ocioDim).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func statsGrid(_ f: FinishedRide) -> some View {
        let s = f.summary, r = f.draft
        let dur = s?["dur"].double ?? r.elapsed
        let dist = s?["dist"].double ?? r.dist
        let moving = s?["moving"].double ?? r.moving
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            RStat(label: "Distancia", value: rFmtKm(dist), icon: "point.topleft.down.curvedto.point.bottomright.up").stagger(0)
            RStat(label: "Tiempo", value: rFmtDur(dur), icon: "clock").stagger(1)
            RStat(label: "En marcha", value: rFmtDur(moving), icon: "figure.walk.motion").stagger(2)
            RStat(label: "Media", value: rFmtSpd(s?["avg"].double ?? (dur > 0 ? dist / dur : 0)), icon: "gauge.with.dots.needle.33percent").stagger(3)
            RStat(label: "Máxima", value: rFmtSpd(s?["max"].double ?? r.maxSpd), icon: "gauge.with.dots.needle.100percent").stagger(4)
            RStat(label: "Desnivel", value: "\(Int(s?["elevGain"].double ?? r.elevGain)) m", icon: "mountain.2").stagger(5)
        }
    }

    private func editCard(_ f: FinishedRide) -> some View {
        VStack(spacing: 10) {
            TextField("", text: $name, prompt: Text("Nombre de la ruta").foregroundColor(Color.ocioDim))
                .foregroundStyle(Color.ocioText).padding(12).background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
            Picker("", selection: $mode) { Text("Coche").tag("car"); Text("Moto").tag("moto") }.pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: mode)
            Button(saving ? "Guardando…" : "Guardar cambios") { Task { await save(f) } }
                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 38)
                .disabled(saving || (name == (f.draft.name ?? f.summary?["name"].string ?? "") && mode == f.draft.mode))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.ocioCard.opacity(0.85)))
    }

    private func save(_ f: FinishedRide) async {
        saving = true; defer { saving = false }
        if f.uploaded {
            do {
                let j = try await RutasAPI.call("/rides/\(f.id)/edit", body: ["name": name, "mode": mode])
                rec.finished?.summary = j["ride"]; rec.finished?.draft.name = name; rec.finished?.draft.mode = mode
                NotificationCenter.default.post(name: .rutasChanged, object: nil)
                Haptics.success()
            } catch { Haptics.error() }
        } else {
            rec.editPending(f.id, name: name, mode: mode)
            Haptics.success()
        }
    }
}
