import SwiftUI
import MapKit
import Charts
import Photos

// MARK: - Map with the route coloured by speed

let rSpeedPalette: [Color] = [
    // slow → fast, same colours as the route maps in Ocio › Rutas
    Color(red: 0.44, green: 0.66, blue: 1), Color(red: 0.65, green: 0.55, blue: 1), .ocioAccent,
    Color(red: 1, green: 0.42, blue: 0.36), Color(red: 1, green: 0.7, blue: 0.28),
]

func speedSegments(_ t: RideTrack) -> [(coords: [CLLocationCoordinate2D], color: Color)] {
    var idx = Array(t.coords.indices)
    if idx.count > 900 { let step = Double(idx.count) / 900; idx = stride(from: 0.0, to: Double(idx.count), by: step).map { Int($0) } + [t.coords.count - 1] }
    guard idx.count > 1 else { return [] }
    let sorted = t.speeds.sorted()
    let top = max(sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * 0.95)], 1)
    if top <= 1 { return [(idx.map { t.coords[$0] }, Color.ocioAccent)] }
    func bucket(_ i: Int) -> Int { min(rSpeedPalette.count - 1, Int(t.speeds[i] / top * Double(rSpeedPalette.count))) }
    var out: [(coords: [CLLocationCoordinate2D], color: Color)] = []
    var cur = [t.coords[idx[0]]], b = bucket(idx[0])
    for i in idx.dropFirst() {
        cur.append(t.coords[i])
        let nb = bucket(i)
        if nb != b { out.append((cur, rSpeedPalette[b])); cur = [t.coords[i]]; b = nb }
    }
    if cur.count > 1 { out.append((cur, rSpeedPalette[b])) }
    return out
}

struct SpeedMap: View {
    let track: RideTrack
    var stops: [CLLocationCoordinate2D] = []
    var body: some View {
        let segs = speedSegments(track)
        Map(initialPosition: .automatic) {
            ForEach(0..<segs.count, id: \.self) { i in
                MapPolyline(coordinates: segs[i].coords).stroke(segs[i].color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            ForEach(0..<stops.count, id: \.self) { i in
                Annotation("", coordinate: stops[i]) {
                    Image(systemName: "pause.circle.fill").font(.caption).foregroundStyle(Color.yellow).background(Circle().fill(.black))
                }
            }
            if let f = track.coords.first {
                Annotation("", coordinate: f) { Circle().fill(Color.origenOK).frame(width: 12, height: 12).overlay(Circle().stroke(.black, lineWidth: 2)) }
            }
            if let l = track.coords.last, track.coords.count > 1 {
                Annotation("", coordinate: l) {
                    Image(systemName: "flag.checkered").font(.caption.weight(.bold)).foregroundStyle(Color.ocioInk).padding(4).background(Circle().fill(Color.ocioText))
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .environment(\.colorScheme, .dark)
    }
}

/// Small route outline (list thumbnails, share card).
struct RouteShape: Shape {
    let coords: [CLLocationCoordinate2D]
    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard coords.count > 1 else { return p }
        let lat0 = coords.map(\.latitude).reduce(0, +) / Double(coords.count)
        let k = cos(lat0 * .pi / 180)
        let xs = coords.map { $0.longitude * k }, ys = coords.map { $0.latitude }
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let w = max(maxX - minX, 1e-9), h = max(maxY - minY, 1e-9)
        let s = min(rect.width / w, rect.height / h)
        let ox = rect.minX + (rect.width - w * s) / 2, oy = rect.minY + (rect.height - h * s) / 2
        for i in coords.indices {
            let pt = CGPoint(x: ox + (xs[i] - minX) * s, y: oy + (maxY - ys[i]) * s)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

// MARK: - History

struct RutasHistoryView: View {
    @State private var rides: [JSON] = []
    @State private var total = 0
    @AppStorage("rutasFilter") private var filter = "all"
    @State private var err: String?
    @State private var loading = false
    @State private var end = false
    @State private var open: RideIDRef?

    var body: some View {
        VStack(spacing: 10) {
            Picker("", selection: $filter.animation(.spring(response: 0.4))) {
                Text("Todas").tag("all"); Text("Coche").tag("car"); Text("Moto").tag("moto")
            }
            .pickerStyle(.segmented).sensoryFeedback(.selection, trigger: filter)
            if let err, rides.isEmpty { OffCard(icon: "map", title: "Sin rutas del PC", text: err) }
            if rides.isEmpty && err == nil && !loading {
                VStack(spacing: 8) {
                    Image(systemName: "road.lanes").font(.system(size: 38)).foregroundStyle(Color.ocioDim)
                    Text("Aún no hay rutas. ¡Dale a Empezar!").foregroundStyle(Color.ocioDim)
                }.padding(30)
            }
            if rides.isEmpty && loading { Shimmer() }
            ForEach(Array(rides.enumerated()), id: \.element["id"].string) { i, r in
                Button { open = RideIDRef(id: r["id"].string ?? "") } label: { RideRow(r: r) }
                    .buttonStyle(PressStyle()).stagger(i)
                    .onAppear { if i == rides.count - 1 && !end { Task { await load(more: true) } } }
            }
            if loading && !rides.isEmpty { ProgressView().tint(Color.ocioAccent).padding() }
            if !rides.isEmpty { Text("\(rides.count) de \(total) rutas").font(.caption2).foregroundStyle(Color.ocioDim) }
        }
        .task(id: filter) { await load(more: false) }
        .onReceive(NotificationCenter.default.publisher(for: .rutasChanged)) { _ in Task { await load(more: false) } }
        .sheet(item: $open) { r in
            RideDetailView(id: r.id) { Task { await load(more: false) } }
                .presentationBackground(Color.ocioBG).presentationDragIndicator(.visible)
        }
    }

    private func load(more: Bool) async {
        guard !loading else { return }
        loading = true; defer { loading = false }
        var path = "/rides?limit=20" + (filter == "all" ? "" : "&mode=\(filter)")
        if more, let last = rides.last?["start"].double { path += "&before=\(Int(last))" }
        do {
            let j = more ? try await RutasAPI.call(path) : try await RideCache.fetch(path, key: "list-\(filter)")
            let got = j["rides"].array
            total = j["total"].int ?? got.count
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                if more { rides += got.filter { g in !rides.contains { $0["id"] == g["id"] } } } else { rides = got }
            }
            end = got.count < 20
            err = nil
        } catch { err = (error as? HubError)?.text ?? "Sin conexión con el PC"; end = true }
    }
}

struct RideRow: View {
    let r: JSON
    var body: some View {
        let mode = r["mode"].string ?? "car"
        let start = r["start"].date
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04))
                RouteShape(coords: RideTrack(poly: r["poly"]).coords)
                    .stroke(Color.ocioAccent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).padding(7)
            }
            .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: rModeIcon(mode)).font(.caption).foregroundStyle(Color.ocioAccent)
                    Text(r["name"].string ?? "Ruta").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ocioText).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(start.map { $0.formatted(.dateTime.day().month(.abbreviated).hour().minute()) } ?? "").font(.caption2).foregroundStyle(Color.ocioDim)
                }
                HStack(spacing: 12) {
                    Text(rFmtKm(r["dist"].double ?? 0)).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(Color.ocioText)
                    Text(rFmtDur(r["dur"].double ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(Color.ocioDim)
                    Text("Ø " + rFmtSpd(r["avg"].double ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(Color.ocioDim)
                    if r["carplay"].bool { Image(systemName: "carplay").font(.caption2).foregroundStyle(Color.ocioDim) }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.ocioCard.opacity(0.9)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.ocioAccent.opacity(0.15)))
        .contentShape(Rectangle())
    }
}

// MARK: - Detail

struct RideDetailView: View {
    let id: String
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var j: JSON?
    @State private var err: String?
    @State private var name = ""
    @State private var mode = "car"
    @State private var confirmDelete = false
    @State private var card = false
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let j {
                        let r = j["ride"]
                        let pts = RideTrack(json: j["points"])
                        let track = pts.coords.count > 1 ? pts : RideTrack(poly: r["poly"])
                        SpeedMap(track: track, stops: stops(r["stops"])).frame(height: 320).clipShape(RoundedRectangle(cornerRadius: 22))
                            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.ocioAccent.opacity(0.2)))
                        if let c = Optional(j["compare"]), !c.isNull { CompareLine(c: c) }
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            RStat(label: "Distancia", value: rFmtKm(r["dist"].double ?? 0), icon: "road.lanes").stagger(0)
                            RStat(label: "Tiempo", value: rFmtDur(r["dur"].double ?? 0), icon: "clock").stagger(1)
                            RStat(label: "En marcha", value: rFmtDur(r["moving"].double ?? 0), icon: "figure.walk.motion").stagger(2)
                            RStat(label: "Media", value: rFmtSpd(r["avg"].double ?? 0), icon: "gauge.with.dots.needle.33percent").stagger(3)
                            RStat(label: "Máxima", value: rFmtSpd(r["max"].double ?? 0), icon: "gauge.with.dots.needle.100percent").stagger(4)
                            RStat(label: "Paradas", value: "\(r["stops"].int ?? r["stops"].array.count)", icon: "pause.circle").stagger(5)
                        }
                        if pts.alts.contains(where: { $0 != 0 }) { elevation(pts, gain: r["elevGain"].double ?? 0) }
                        editCard
                        HStack(spacing: 10) {
                            action("Tarjeta", "square.and.arrow.up") { card = true }
                            action("GPX", "doc.badge.arrow.up") { Task { await gpx(r["name"].string ?? "ruta") } }
                            action("Borrar", "trash", tint: .red) { Haptics.warning(); confirmDelete = true }
                        }
                        .sheet(isPresented: $card) {
                            ShareCardView(track: track, dist: r["dist"].double ?? 0, dur: r["dur"].double ?? 0, mode: r["mode"].string ?? "car", title: r["name"].string ?? "")
                                .presentationBackground(Color.ocioBG)
                        }
                    } else if let err { OffCard(icon: "map", title: "No se pudo abrir", text: err) }
                    else { Shimmer() }
                }
                .padding(16)
            }
            .background(OcioBackground())
            .navigationTitle(j?["ride"]["name"].string ?? "Ruta").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } } }
            .confirmationDialog("¿Borrar esta ruta del PC y del móvil?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Borrar ruta", role: .destructive) { Task { await delete() } }
            } message: { Text("No se puede deshacer.") }
        }
        .tint(Color.ocioAccent)
        .task { await load() }
    }

    private var editCard: some View {
        VStack(spacing: 10) {
            TextField("", text: $name, prompt: Text("Nombre de la ruta").foregroundColor(Color.ocioDim))
                .foregroundStyle(Color.ocioText).padding(12).background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)))
            Picker("", selection: $mode) { Text("Coche").tag("car"); Text("Moto").tag("moto") }.pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: mode)
            if name != (j?["ride"]["name"].string ?? "") || mode != (j?["ride"]["mode"].string ?? "car") {
                Button(busy ? "Guardando…" : "Guardar cambios") { Task { await save() } }.font(.subheadline.weight(.semibold)).disabled(busy)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.ocioCard.opacity(0.85)))
        .animation(.spring(response: 0.35), value: name)
        .animation(.spring(response: 0.35), value: mode)
    }

    private func action(_ t: String, _ icon: String, tint: Color = .ocioAccent, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 6) { Image(systemName: icon).font(.title3); Text(t).font(.caption.weight(.semibold)) }
                .foregroundStyle(tint).frame(maxWidth: .infinity, minHeight: 64)
                .background(RoundedRectangle(cornerRadius: 16).fill(tint.opacity(0.12)))
        }
        .buttonStyle(PressStyle()).disabled(busy)
    }

    private func elevation(_ t: RideTrack, gain: Double) -> some View {
        let cd = t.cumDist
        let n = t.coords.count
        let step = max(1, n / 250)
        let samples = stride(from: 0, to: n, by: step).map { (km: cd[$0] / 1000, alt: t.alts[$0]) }
        let lo = (samples.map(\.alt).min() ?? 0) - 10
        return Card(title: "Altitud · +\(Int(gain)) m") {
            Chart(Array(samples.enumerated()), id: \.offset) { _, s in
                AreaMark(x: .value("km", s.km), yStart: .value("min", lo), yEnd: .value("m", s.alt))
                    .foregroundStyle(LinearGradient(colors: [Color.ocioAccent.opacity(0.5), Color.ocioAccent.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.catmullRom)
                LineMark(x: .value("km", s.km), y: .value("m", s.alt)).foregroundStyle(Color.ocioAccent).interpolationMethod(.catmullRom)
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis { AxisMarks { v in AxisValueLabel { if let d = v.as(Double.self) { Text("\(Int(d)) km") } } } }
            .frame(height: 150)
        }
    }

    private func stops(_ s: JSON) -> [CLLocationCoordinate2D] {
        s.array.compactMap { x in
            if let a = x[0].double, let b = x[1].double { return CLLocationCoordinate2D(latitude: a, longitude: b) }
            if let a = x["lat"].double, let b = x["lon"].double ?? x["lng"].double { return CLLocationCoordinate2D(latitude: a, longitude: b) }
            return nil
        }
    }

    private func load() async {
        do {
            let r = try await RideCache.fetch("/rides/\(RutasAPI.esc(id))", key: "ride-\(id)")
            withAnimation(.spring) { j = r }
            name = r["ride"]["name"].string ?? ""; mode = r["ride"]["mode"].string ?? "car"
        } catch { err = (error as? HubError)?.text ?? "Sin conexión con el PC" }
    }
    private func save() async {
        busy = true; defer { busy = false }
        do {
            _ = try await RutasAPI.call("/rides/\(RutasAPI.esc(id))/edit", body: ["name": name, "mode": mode])
            RideCache.remove("ride-\(id)")
            await load(); changed(); Haptics.success()
        } catch { Haptics.error() }
    }
    private func delete() async {
        busy = true; defer { busy = false }
        do {
            _ = try await RutasAPI.call("/rides/\(RutasAPI.esc(id))/delete", body: [String: Any]())
            RideCache.remove("ride-\(id)")
            Haptics.success(); changed(); dismiss()
        } catch { err = (error as? HubError)?.text; Haptics.error() }
    }
    private func gpx(_ name: String) async {
        busy = true; defer { busy = false }
        do {
            let d = try await RutasAPI.data("/rides/\(RutasAPI.esc(id))/gpx")
            let safe = name.components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined().trimmingCharacters(in: .whitespaces)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent((safe.isEmpty ? "ruta" : safe) + ".gpx")
            try d.write(to: url)
            Haptics.success()
            ShareSheet.present([url])
        } catch { Haptics.error() }
    }
}

struct CompareLine: View {
    let c: JSON
    var body: some View {
        let rank = c["rank"].int ?? 0, times = c["times"].int ?? 0
        HStack(spacing: 10) {
            Image(systemName: rank == 1 ? "trophy.fill" : "stopwatch").foregroundStyle(rank == 1 ? Color.yellow : Color.ocioAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text(rank == 1 ? (times > 1 ? "Tu mejor tiempo en esta ruta" : "Primera vez por aquí") : "\(rFmtDelta(c["deltaBest"].double ?? 0)) vs tu mejor")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ocioText)
                Text("\(c["routeName"].string ?? "Ruta") · \(rank)º de \(times) · mejor \(rFmtDur(c["best"].double ?? 0))").font(.caption).foregroundStyle(Color.ocioDim)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill((rank == 1 ? Color.yellow : Color.ocioAccent).opacity(0.1)))
    }
}

// MARK: - Stats

struct RutasStatsView: View {
    @AppStorage("rutasPeriod") private var period = "month"
    @State private var s: JSON?
    @State private var routes: [JSON] = []
    @State private var heat: [[CLLocationCoordinate2D]] = []
    @State private var err: String?
    @State private var open: RideIDRef?
    @State private var bigHeat = false
    @State private var rename: JSON?
    @State private var newName = ""

    var body: some View {
        VStack(spacing: 12) {
            Picker("", selection: $period.animation(.spring(response: 0.4))) {
                Text("Semana").tag("week"); Text("Mes").tag("month"); Text("Año").tag("year"); Text("Todo").tag("all")
            }
            .pickerStyle(.segmented).sensoryFeedback(.selection, trigger: period)
            if let err, s == nil { OffCard(icon: "chart.bar", title: "Sin estadísticas", text: err) }
            if let s {
                totals(s["totals"])
                chart(s["buckets"].array)
                records(s)
            } else if err == nil { Shimmer() }
            if !routes.isEmpty { routesCard }
            if !heat.isEmpty { heatCard }
        }
        .task(id: period) { await load() }
        .task { await loadOnce() }
        .onReceive(NotificationCenter.default.publisher(for: .rutasChanged)) { _ in Task { await load(); await loadOnce() } }
        .sheet(item: $open) { r in RideDetailView(id: r.id) { Task { await load() } }.presentationBackground(Color.ocioBG) }
        .fullScreenCover(isPresented: $bigHeat) {
            ZStack(alignment: .topTrailing) {
                HeatMap(lines: heat).ignoresSafeArea()
                Button { bigHeat = false } label: { Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white.opacity(0.85)) }.padding()
            }
        }
        .alert("Nombre de la ruta", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } })) {
            TextField("Nombre", text: $newName)
            Button("Guardar") { if let r = rename?["id"].string { Task { await saveRouteName(r) } } }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func totals(_ t: JSON) -> some View {
        let a = t["all"]
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                RStat(label: "Rutas", value: "\(a["n"].int ?? 0)", icon: "number").stagger(0)
                RStat(label: "Distancia", value: rFmtKm(a["dist"].double ?? 0), icon: "road.lanes").stagger(1)
            }
            HStack(spacing: 8) {
                RStat(label: "Al volante", value: rFmtDur(a["dur"].double ?? 0), icon: "clock").stagger(2)
                RStat(label: "Máxima", value: rFmtSpd(a["max"].double ?? 0), icon: "gauge.with.dots.needle.100percent").stagger(3)
            }
            HStack(spacing: 8) {
                RStat(label: "Coche · \(t["car"]["n"].int ?? 0)", value: rFmtKm(t["car"]["dist"].double ?? 0), icon: "car.fill").stagger(4)
                RStat(label: "Moto · \(t["moto"]["n"].int ?? 0)", value: rFmtKm(t["moto"]["dist"].double ?? 0), icon: rModeIcon("moto"), tint: .yellow).stagger(5)
            }
        }
    }

    private func chart(_ b: [JSON]) -> some View {
        Card(title: "Kilómetros") {
            Chart {
                ForEach(Array(b.enumerated()), id: \.offset) { _, x in
                    BarMark(x: .value("p", x["label"].string ?? ""), y: .value("km", (x["car"].double ?? 0) / 1000)).foregroundStyle(by: .value("Modo", "Coche")).cornerRadius(3)
                    BarMark(x: .value("p", x["label"].string ?? ""), y: .value("km", (x["moto"].double ?? 0) / 1000)).foregroundStyle(by: .value("Modo", "Moto")).cornerRadius(3)
                }
            }
            .chartForegroundStyleScale(["Coche": Color.ocioAccent, "Moto": Color.yellow])
            .chartLegend(position: .top, alignment: .trailing)
            .frame(height: 180)
            .animation(.spring(response: 0.6), value: b.count)
        }
    }

    @ViewBuilder private func records(_ s: JSON) -> some View {
        let l = s["longest"], f = s["fastest"]
        if !l.isNull || !f.isNull {
            Card(title: "Récords") {
                if !l.isNull { recordRow("La más larga", l, rFmtKm(l["dist"].double ?? 0)) }
                if !f.isNull { recordRow("La más rápida", f, rFmtSpd(f["max"].double ?? 0)) }
                ForEach(Array(s["records"].array.enumerated()), id: \.offset) { _, x in
                    if let label = x["label"].string { KV(k: label, v: x["value"].string ?? "", state: "ok") }
                }
            }
        }
    }
    private func recordRow(_ t: String, _ r: JSON, _ v: String) -> some View {
        Button { open = RideIDRef(id: r["id"].string ?? "") } label: {
            HStack {
                Image(systemName: rModeIcon(r["mode"].string ?? "car")).foregroundStyle(Color.ocioAccent).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(t).font(.caption).foregroundStyle(Color.ocioDim)
                    Text(r["name"].string ?? "Ruta").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ocioText).lineLimit(1)
                }
                Spacer()
                Text(v).font(.headline.monospacedDigit()).foregroundStyle(Color.ocioText)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.ocioDim)
            }
        }
        .buttonStyle(PressStyle())
    }

    private var routesCard: some View {
        Card(title: "Rutas repetidas") {
            ForEach(Array(routes.prefix(12).enumerated()), id: \.offset) { _, r in
                HStack(spacing: 10) {
                    ZStack {
                        Text("\(r["times"].int ?? 0)×").font(.caption.weight(.heavy).monospacedDigit()).foregroundStyle(Color.black)
                    }
                    .frame(width: 34, height: 34).background(Circle().fill(Color.ocioAccent))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r["name"].string ?? "Ruta").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ocioText).lineLimit(1)
                        Text("\(rFmtKm(r["dist"].double ?? 0)) · mejor \(rFmtDur(r["best"].double ?? 0)) · media \(rFmtDur(r["avg"].double ?? 0))")
                            .font(.caption.monospacedDigit()).foregroundStyle(Color.ocioDim)
                    }
                    Spacer()
                    Button { newName = r["name"].string ?? ""; rename = r } label: { Image(systemName: "pencil").foregroundStyle(Color.ocioDim) }
                }
            }
        }
    }

    private var heatCard: some View {
        Card(title: "Por donde has ido") {
            HeatMap(lines: heat).frame(height: 280).clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .bottomTrailing) {
                    Button { bigHeat = true } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.footnote.weight(.bold)).foregroundStyle(Color.ocioInk)
                            .padding(9).background(Circle().fill(Color.ocioAccent))
                    }
                    .padding(10)
                }
        }
    }

    private func load() async {
        do {
            let j = try await RideCache.fetch("/rides/stats?period=\(period)", key: "stats-\(period)")
            withAnimation(.spring(response: 0.5)) { s = j }; err = nil
        } catch { err = (error as? HubError)?.text ?? "Sin conexión con el PC" }
    }
    private func loadOnce() async {
        if let j = try? await RideCache.fetch("/rides/routes", key: "routes") { withAnimation(.spring) { routes = j["routes"].array } }
        if let j = try? await RideCache.fetch("/rides/heat", key: "heat") {
            let l = j["lines"].array.map { line in line.array.compactMap { p -> CLLocationCoordinate2D? in
                guard let a = p[0].double, let b = p[1].double else { return nil }; return CLLocationCoordinate2D(latitude: a, longitude: b) } }
            withAnimation(.spring) { heat = l.filter { $0.count > 1 } }
        }
    }
    private func saveRouteName(_ id: String) async {
        do {
            _ = try await RutasAPI.call("/rides/route/\(RutasAPI.esc(id))/name", body: ["name": newName])
            RideCache.remove("routes"); await loadOnce(); Haptics.success()
        } catch { Haptics.error() }
    }
}

struct HeatMap: View {
    let lines: [[CLLocationCoordinate2D]]
    var body: some View {
        Map(initialPosition: .automatic) {
            ForEach(0..<lines.count, id: \.self) { i in
                MapPolyline(coordinates: lines[i]).stroke(Color.ocioAccent.opacity(0.45), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Share card (Strava style, transparent PNG)

struct ShareCardContent: View {
    let style: String
    let coords: [CLLocationCoordinate2D]
    let dist: Double, dur: Double, mode: String, title: String
    let mapImg: UIImage?

    var body: some View {
        VStack(spacing: 14) {
            if style == "map", let m = mapImg {
                Image(uiImage: m).resizable().scaledToFill().frame(width: 332, height: 300).clipShape(RoundedRectangle(cornerRadius: 22))
            } else {
                RouteShape(coords: coords)
                    .stroke(LinearGradient(colors: [Color(red: 1, green: 0.85, blue: 0.3), .ocioAccent, Color(red: 0.95, green: 0.25, blue: 0.2)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                    .shadow(color: Color.ocioAccent.opacity(0.8), radius: 8)
                    .frame(width: 320, height: style == "line" ? 320 : 270)
                    .padding(8)
            }
            if style != "line" {
                HStack(spacing: 0) {
                    stat(rFmtKm(dist, unit: false), "km")
                    stat(rFmtDur(dur), "tiempo")
                    stat(rFmtSpd(dur > 0 ? dist / dur : 0, unit: false), "km/h media")
                }
                HStack(spacing: 6) {
                    Image(systemName: rModeIcon(mode))
                    Text(title.isEmpty ? rModeName(mode) : title).lineLimit(1)
                    Text("· ATRIO").foregroundStyle(Color.ocioAccent)
                }
                .font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 3)
            }
        }
        .padding(style == "map" ? 14 : 0)
        .background { if style == "map" { RoundedRectangle(cornerRadius: 30).fill(Color.black.opacity(0.78)) } }
    }

    private func stat(_ v: String, _ l: String) -> some View {
        VStack(spacing: 0) {
            Text(v).font(.system(size: 30, weight: .heavy, design: .rounded).monospacedDigit()).foregroundStyle(.white).minimumScaleFactor(0.5).lineLimit(1)
            Text(l.uppercased()).font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(.white.opacity(0.8))
        }
        .shadow(color: .black.opacity(0.6), radius: 4)
        .frame(width: 110)
    }
}

struct ShareCardView: View {
    let track: RideTrack
    let dist: Double, dur: Double, mode: String, title: String
    @Environment(\.dismiss) private var dismiss
    @State private var style = "stats"
    @State private var img: UIImage?
    @State private var mapImg: UIImage?
    @State private var saved = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Pills(items: [("line", "Solo línea", nil), ("stats", "Línea + datos", nil), ("map", "Sobre mapa", nil)], sel: $style)
                ZStack {
                    Checkerboard().clipShape(RoundedRectangle(cornerRadius: 20))
                    if let img {
                        Image(uiImage: img).resizable().scaledToFit().padding(16)
                            .id(style).transition(.scale(scale: 0.9).combined(with: .opacity))
                    } else { ProgressView().tint(Color.ocioAccent) }
                }
                .frame(maxHeight: .infinity)
                .animation(.spring(response: 0.45, dampingFraction: 0.8), value: style)
                Text(style == "map" ? "Fondo de mapa" : "Fondo transparente: pégala encima de tu foto o vídeo").font(.caption).foregroundStyle(Color.ocioDim)
                VStack(spacing: 10) {
                    Button { instagram() } label: {
                        Label("Historia de Instagram", systemImage: "camera.circle.fill").font(.headline).foregroundStyle(Color.ocioInk)
                            .frame(maxWidth: .infinity, minHeight: 50).background(Capsule().fill(LinearGradient(colors: [Color(red: 1, green: 0.75, blue: 0.2), Color.ocioAccent, Color(red: 0.85, green: 0.15, blue: 0.5)], startPoint: .leading, endPoint: .trailing)))
                    }
                    .buttonStyle(PressStyle())
                    HStack(spacing: 10) {
                        Button { share() } label: { Label("Compartir", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44).background(Capsule().fill(Color.white.opacity(0.08))) }
                        Button { savePhoto() } label: {
                            Label(saved ? "Guardada" : "Guardar en Fotos", systemImage: saved ? "checkmark" : "photo.badge.arrow.down").contentTransition(.symbolEffect(.replace))
                                .frame(maxWidth: .infinity, minHeight: 44).background(Capsule().fill(Color.white.opacity(0.08)))
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                }
                .disabled(img == nil)
            }
            .padding(16)
            .background(Color.ocioBG.ignoresSafeArea())
            .navigationTitle("Compartir ruta").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } } }
        }
        .tint(Color.ocioAccent)
        .task(id: style) { await render() }
    }

    private func render() async {
        if style == "map" && mapImg == nil { mapImg = await snapshot() }
        let content = ShareCardContent(style: style, coords: thin(track.coords, 1200), dist: dist, dur: dur, mode: mode, title: title, mapImg: mapImg)
            .frame(width: 360).fixedSize(horizontal: false, vertical: true)
        let r = ImageRenderer(content: content)
        r.scale = 3
        r.isOpaque = false
        withAnimation { img = r.uiImage }
    }

    private func snapshot() async -> UIImage? {
        let c = track.coords
        guard c.count > 1 else { return nil }
        let lats = c.map(\.latitude), lons = c.map(\.longitude)
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2, longitude: (lons.min()! + lons.max()!) / 2)
        let span = MKCoordinateSpan(latitudeDelta: (lats.max()! - lats.min()!) * 1.35 + 0.002, longitudeDelta: (lons.max()! - lons.min()!) * 1.35 + 0.002)
        let o = MKMapSnapshotter.Options()
        o.region = MKCoordinateRegion(center: center, span: span)
        o.size = CGSize(width: 332, height: 300)
        o.scale = 3
        o.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        o.pointOfInterestFilter = .excludingAll
        guard let snap = try? await MKMapSnapshotter(options: o).start() else { return nil }
        let pts = thin(c, 1500).map { snap.point(for: $0) }
        return UIGraphicsImageRenderer(size: o.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 3; return f }()).image { ctx in
            snap.image.draw(at: .zero)
            let p = UIBezierPath()
            for (i, pt) in pts.enumerated() { if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) } }
            p.lineWidth = 5; p.lineCapStyle = .round; p.lineJoinStyle = .round
            ctx.cgContext.setShadow(offset: .zero, blur: 8, color: UIColor(red: 1, green: 0.48, blue: 0.72, alpha: 0.9).cgColor)
            UIColor(red: 1, green: 0.48, blue: 0.72, alpha: 1).setStroke()
            p.stroke()
        }
    }

    private var png: Data? { img?.pngData() }

    private func instagram() {
        guard let png else { return }
        let appID = ((Bundle.main.object(forInfoDictionaryKey: "MWDAT") as? [String: Any])?["MetaAppID"] as? String) ?? ""
        guard let url = URL(string: "instagram-stories://share?source_application=\(appID)"), UIApplication.shared.canOpenURL(url) else {
            Haptics.warning(); share(); return
        }
        UIPasteboard.general.setItems([[
            "com.instagram.sharedSticker.stickerImage": png,
            "com.instagram.sharedSticker.backgroundTopColor": "#2A0E06",
            "com.instagram.sharedSticker.backgroundBottomColor": "#0A0403",
        ]], options: [.expirationDate: Date().addingTimeInterval(300)])
        Haptics.success()
        UIApplication.shared.open(url)
    }

    private func share() {
        guard let png else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ruta-origen.png")
        try? png.write(to: url)
        ShareSheet.present([url])
    }

    private func savePhoto() {
        guard let png else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { st in
            guard st == .authorized || st == .limited else { Task { @MainActor in Haptics.error() }; return }
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: png, options: nil)   // PNG keeps the alpha channel
            }) { ok, _ in Task { @MainActor in if ok { Haptics.success(); withAnimation { saved = true } } else { Haptics.error() } } }
        }
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 14
            for y in stride(from: 0, to: size.height, by: s) {
                for x in stride(from: 0, to: size.width, by: s) where (Int(x / s) + Int(y / s)) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(.white.opacity(0.06)))
                }
            }
        }
        .background(Color.white.opacity(0.03))
    }
}
