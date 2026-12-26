import SwiftUI
import WidgetKit

// «Latas»: the small square only. A can that fills up with the month's energy drinks, how many, and what they cost.

private let verde = Color(red: 61/255, green: 1, blue: 143/255)
private let apagado = Color(red: 143/255, green: 181/255, blue: 163/255)

struct LatasEntrada: TimelineEntry { let date: Date; let r: LataResumen }

struct LatasProveedor: TimelineProvider {
    static let ejemplo = LataResumen(month: "", n: 14, spent: 21.4, est: false, free: 3, fav: "Monster Mango Loco", favN: 6, record: 18)
    func placeholder(in context: Context) -> LatasEntrada { .init(date: .now, r: Self.ejemplo) }
    func getSnapshot(in context: Context, completion: @escaping (LatasEntrada) -> Void) {
        completion(.init(date: .now, r: LataGrupo.read()?.at(.now) ?? (context.isPreview ? Self.ejemplo : LataResumen())))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<LatasEntrada>) -> Void) {
        let base = LataGrupo.read() ?? LataResumen(), now = Date()
        var out = [LatasEntrada(date: now, r: base.at(now))]
        if let next = Calendar.current.dateInterval(of: .month, for: now)?.end { out.append(.init(date: next.addingTimeInterval(1), r: base.at(next.addingTimeInterval(1)))) }   // back to zero on the 1st
        completion(Timeline(entries: out, policy: .never))   // the app reloads it when something changes
    }
}

struct LataForma: Shape {
    func path(in r: CGRect) -> Path {
        let n = r.width * 0.15, h = r.height * 0.085, q = r.width * 0.07
        var p = Path()
        p.move(to: CGPoint(x: r.minX + n + q, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX - n - q, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - n, y: r.minY + q), control: CGPoint(x: r.maxX - n, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + h * 1.7), control: CGPoint(x: r.maxX, y: r.minY + h))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - h * 1.7))
        p.addQuadCurve(to: CGPoint(x: r.maxX - n, y: r.maxY - q), control: CGPoint(x: r.maxX, y: r.maxY - h))
        p.addQuadCurve(to: CGPoint(x: r.maxX - n - q, y: r.maxY), control: CGPoint(x: r.maxX - n, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + n + q, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX + n, y: r.maxY - q), control: CGPoint(x: r.minX + n, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - h * 1.7), control: CGPoint(x: r.minX, y: r.maxY - h))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + h * 1.7))
        p.addQuadCurve(to: CGPoint(x: r.minX + n, y: r.minY + q), control: CGPoint(x: r.minX, y: r.minY + h))
        p.addQuadCurve(to: CGPoint(x: r.minX + n + q, y: r.minY), control: CGPoint(x: r.minX + n, y: r.minY))
        p.closeSubpath(); return p
    }
}

struct LatasVista: View {
    let r: LataResumen
    @Environment(\.widgetRenderingMode) private var modo
    private var foot: String { r.pending > 0 ? (r.pending == 1 ? "1 sin procesar" : "\(r.pending) sin procesar") : r.fav.isEmpty ? "Aún sin latas" : r.fav }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                ZStack(alignment: .bottom) {
                    LataForma().fill(Color.white.opacity(0.13))
                    GeometryReader { g in
                        VStack(spacing: 0) { Spacer(minLength: 0); Rectangle().fill(modo == .fullColor ? AnyShapeStyle(LinearGradient(colors: [verde, Color(red: 18/255, green: 178/255, blue: 96/255)], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Color.white)).frame(height: g.size.height * r.level) }
                    }.clipShape(LataForma()).widgetAccentable()
                }
                .frame(width: 42, height: 76).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(r.total)").font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit().minimumScaleFactor(0.5).contentTransition(.numericText()).widgetAccentable()
                    Text(r.total == 1 ? "lata" : "latas").font(.system(size: 13, weight: .semibold)).foregroundStyle(modo == .fullColor ? apagado : .white.opacity(0.7))
                }.lineLimit(1)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 1) {
                Text(r.money).font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(modo == .fullColor ? verde : .white)
                Text(foot).font(.system(size: 12, weight: .medium)).foregroundStyle(modo == .fullColor ? apagado : .white.opacity(0.7))
            }.lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
}

struct LatasWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OrigenLatas", provider: LatasProveedor()) { e in
            LatasVista(r: e.r)
                .containerBackground(for: .widget) { LinearGradient(colors: [Color(red: 14/255, green: 44/255, blue: 30/255), Color(red: 5/255, green: 16/255, blue: 11/255)], startPoint: .topLeading, endPoint: .bottomTrailing) }
                .widgetURL(URL(string: "origen://hub/ocio/latas"))
        }
        .configurationDisplayName("Latas")
        .description("Las bebidas energéticas del mes y lo que te han costado.")
        .supportedFamilies([.systemSmall])
    }
}
