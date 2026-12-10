import SwiftUI
import NexCore
import NexUI

/// Everyday › Screen Ruler and Protractor.
public enum RulerTool {
    public static let id = "everyday.ruler"
    public static let info = ToolInfo(
        id: id, title: "Screen Ruler and Protractor",
        subtitle: "Measure small things in mm, cm and inches on the screen, and angles with a protractor",
        symbol: "ruler", category: .everyday,
        keywords: ["ruler", "measure", "length", "mm", "cm", "inch", "screen ruler", "lineal", "protractor", "angle", "degrees",
                   "winkelmesser", "calibrate"]
    )
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { RulerToolView() } }
}

struct RulerToolView: View {
    enum Mode: String, CaseIterable, Identifiable { case ruler = "Ruler", protractor = "Protractor"; var id: String { rawValue } }
    @State private var mode: Mode = .ruler
    @AppStorage("everyday.ruler.calibration") private var calibration: Double = 1
    @State private var calibrating = false

    private var pointsPerMM: CGFloat { ScreenScale.defaultPointsPerMM * calibration }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Mode", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                Button { calibrating = true } label: { Label("Calibrate", systemImage: "slider.horizontal.below.rectangle") }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Calibrate")
            }
            .padding(.horizontal).padding(.vertical, 8)
            switch mode {
            case .ruler: RulerCanvas(pointsPerMM: pointsPerMM)
            case .protractor: ProtractorCanvas()
            }
        }
        .sheet(isPresented: $calibrating) { CalibrationSheet(calibration: $calibration) }
    }
}

/// Ticks along both long edges (mm left, inches right) and two draggable lines that measure between them.
struct RulerCanvas: View {
    let pointsPerMM: CGFloat
    @State private var a: CGFloat = 40
    @State private var b: CGFloat = 240
    @State private var horizontal = false

    var body: some View {
        GeometryReader { geo in
            let length = abs(b - a) / pointsPerMM
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in draw(ctx, size) }
                handle(position: $a, size: geo.size)
                handle(position: $b, size: geo.size)
                VStack(spacing: 4) {
                    Text(String(format: "%.1f mm", length)).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                    Text(String(format: "%.2f cm · %.3f in", length / 10, length / 25.4)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    HStack {
                        Button { horizontal.toggle() } label: { Label(horizontal ? "Vertical" : "Horizontal", systemImage: "rotate.right") }
                        Button { a = 0 } label: { Label("Start at Edge", systemImage: "arrow.up.to.line") }
                    }
                    .font(.caption).buttonStyle(.bordered)
                }
                .padding(12)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .accessibilityElement(children: .combine)
            }
        }
        .background(Color(white: 0.06))
        .clipped()
    }

    private func axisLength(_ size: CGSize) -> CGFloat { horizontal ? size.width : size.height }

    private func handle(position: Binding<CGFloat>, size: CGSize) -> some View {
        let p = position.wrappedValue
        let line = Rectangle().fill(Color.accentColor).frame(width: horizontal ? 2 : size.width, height: horizontal ? size.height : 2)
        return line
            .overlay {
                Circle().fill(Color.accentColor).frame(width: 26, height: 26)
                    .overlay(Image(systemName: horizontal ? "arrow.left.and.right" : "arrow.up.and.down").font(.caption2.bold()).foregroundStyle(.black))
            }
            .contentShape(Rectangle().inset(by: -22))
            .position(x: horizontal ? p : size.width / 2, y: horizontal ? size.height / 2 : p)
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let v = horizontal ? g.location.x : g.location.y
                position.wrappedValue = min(max(0, v), axisLength(size))
            })
            .accessibilityElement()
            .accessibilityLabel("Measuring line")
            .accessibilityValue(String(format: "%.0f millimetres", p / pointsPerMM))
            .accessibilityAdjustableAction { dir in
                position.wrappedValue += (dir == .increment ? 1 : -1) * pointsPerMM
            }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let len = axisLength(size)
        let cross = horizontal ? size.height : size.width
        // Millimetres on one edge.
        var mm = 0
        while CGFloat(mm) * pointsPerMM <= len {
            let pos = CGFloat(mm) * pointsPerMM
            let tick: CGFloat = mm % 10 == 0 ? 28 : mm % 5 == 0 ? 18 : 10
            var path = Path()
            if horizontal { path.move(to: CGPoint(x: pos, y: 0)); path.addLine(to: CGPoint(x: pos, y: tick)) }
            else { path.move(to: CGPoint(x: 0, y: pos)); path.addLine(to: CGPoint(x: tick, y: pos)) }
            ctx.stroke(path, with: .color(.white.opacity(mm % 10 == 0 ? 0.95 : 0.6)), lineWidth: mm % 10 == 0 ? 1.5 : 1)
            if mm % 10 == 0 {
                let label = Text("\(mm / 10)").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                ctx.draw(label, at: horizontal ? CGPoint(x: pos, y: 40) : CGPoint(x: 40, y: pos), anchor: .center)
            }
            mm += 1
        }
        // Inches (sixteenths) on the other edge.
        let ppi = pointsPerMM * 25.4
        var s = 0
        while CGFloat(s) * ppi / 16 <= len {
            let pos = CGFloat(s) * ppi / 16
            let tick: CGFloat = s % 16 == 0 ? 28 : s % 8 == 0 ? 20 : s % 4 == 0 ? 14 : s % 2 == 0 ? 10 : 6
            var path = Path()
            if horizontal { path.move(to: CGPoint(x: pos, y: cross)); path.addLine(to: CGPoint(x: pos, y: cross - tick)) }
            else { path.move(to: CGPoint(x: cross, y: pos)); path.addLine(to: CGPoint(x: cross - tick, y: pos)) }
            ctx.stroke(path, with: .color(.white.opacity(0.55)), lineWidth: 1)
            if s % 16 == 0 {
                let label = Text("\(s / 16)\"").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.8))
                ctx.draw(label, at: horizontal ? CGPoint(x: pos, y: cross - 40) : CGPoint(x: cross - 40, y: pos), anchor: .center)
            }
            s += 1
        }
        let band = Path(horizontal ? CGRect(x: min(a, b), y: 0, width: abs(b - a), height: cross) : CGRect(x: 0, y: min(a, b), width: cross, height: abs(b - a)))
        ctx.fill(band, with: .color(Color.accentColor.opacity(0.12)))
    }
}

/// Two arms from a centre point; the angle between them reads live.
struct ProtractorCanvas: View {
    @State private var arm1 = Angle.degrees(0)
    @State private var arm2 = Angle.degrees(60)

    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height * 0.72)
            let radius = min(geo.size.width * 0.46, geo.size.height * 0.62)
            let angle = Self.between(arm1, arm2)
            ZStack {
                Canvas { ctx, _ in draw(ctx, center: center, radius: radius) }
                arm(angle: $arm1, center: center, radius: radius, color: .white)
                arm(angle: $arm2, center: center, radius: radius, color: .accentColor)
                VStack(spacing: 2) {
                    Text(String(format: "%.1f°", angle)).font(.system(size: 38, weight: .bold, design: .rounded)).monospacedDigit()
                    Text(String(format: "Other side %.1f° · %.4f rad", 360 - angle, angle * .pi / 180))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(10)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .position(x: geo.size.width / 2, y: geo.size.height * 0.88)
                .accessibilityElement(children: .combine)
            }
        }
        .background(Color(white: 0.06))
        .clipped()
    }

    static func between(_ a: Angle, _ b: Angle) -> Double {
        var d = abs(a.degrees - b.degrees).truncatingRemainder(dividingBy: 360)
        if d > 180 { d = 360 - d }
        return d
    }

    private func point(_ center: CGPoint, _ r: CGFloat, _ a: Angle) -> CGPoint {
        CGPoint(x: center.x + r * cos(a.radians), y: center.y - r * sin(a.radians))
    }

    private func arm(angle: Binding<Angle>, center: CGPoint, radius: CGFloat, color: Color) -> some View {
        let end = point(center, radius, angle.wrappedValue)
        return ZStack {
            Path { p in p.move(to: center); p.addLine(to: end) }.stroke(color, lineWidth: 2)
            Circle().fill(color).frame(width: 28, height: 28).position(end)
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let dx = g.location.x - center.x, dy = center.y - g.location.y
                    var deg = atan2(dy, dx) * 180 / .pi
                    if deg < 0 { deg += 360 }
                    // Snap to whole degrees, and to 15° steps when close.
                    let snapped = (deg / 15).rounded() * 15
                    angle.wrappedValue = .degrees(abs(snapped - deg) < 1.2 ? snapped : deg.rounded())
                })
                .accessibilityLabel("Protractor arm")
                .accessibilityValue("\(Int(angle.wrappedValue.degrees)) degrees")
                .accessibilityAdjustableAction { dir in
                    angle.wrappedValue = .degrees(angle.wrappedValue.degrees + (dir == .increment ? 1 : -1))
                }
        }
    }

    private func draw(_ ctx: GraphicsContext, center: CGPoint, radius: CGFloat) {
        var circle = Path()
        circle.addArc(center: center, radius: radius, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
        ctx.stroke(circle, with: .color(.white.opacity(0.25)), lineWidth: 1)
        for d in 0..<360 {
            let a = Angle.degrees(Double(d))
            let len: CGFloat = d % 10 == 0 ? 18 : d % 5 == 0 ? 12 : 6
            var p = Path()
            p.move(to: point(center, radius, a)); p.addLine(to: point(center, radius - len, a))
            ctx.stroke(p, with: .color(.white.opacity(d % 10 == 0 ? 0.9 : 0.45)), lineWidth: 1)
            if d % 30 == 0 {
                ctx.draw(Text("\(d)").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.8)),
                         at: point(center, radius - 32, a), anchor: .center)
            }
        }
        // Shade the smaller angle between the arms.
        var delta = (arm2.degrees - arm1.degrees).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        var wedge = Path()
        wedge.move(to: center)
        let steps = max(1, Int(abs(delta)))
        for k in 0...steps {
            wedge.addLine(to: point(center, 48, .degrees(arm1.degrees + delta * Double(k) / Double(steps))))
        }
        wedge.closeSubpath()
        ctx.fill(wedge, with: .color(Color.accentColor.opacity(0.3)))
        ctx.fill(Path(ellipseIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)), with: .color(.white))
    }
}

/// Match a real card or coin to set the exact scale.
struct CalibrationSheet: View {
    @Binding var calibration: Double
    @Environment(\.dismiss) private var dismiss
    @State private var reference: Double = 85.6

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Hold a card or coin against the screen and drag the slider until the box is exactly as wide.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Picker("Reference", selection: $reference) {
                    Text("Bank card (85.6 mm)").tag(85.6)
                    Text("1 € coin (23.25 mm)").tag(23.25)
                    Text("2 € coin (25.75 mm)").tag(25.75)
                    Text("US quarter (24.26 mm)").tag(24.26)
                }
                .pickerStyle(.menu)
                let width = ScreenScale.defaultPointsPerMM * calibration * reference
                RoundedRectangle(cornerRadius: reference > 50 ? 8 : width / 2)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: width, height: reference > 50 ? width * 53.98 / 85.6 : width)
                Slider(value: $calibration, in: 0.85...1.15)
                HStack {
                    Button("Reset") { calibration = 1 }
                    Spacer()
                    Text(String(format: "%+.1f %%", (calibration - 1) * 100)).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding()
            .navigationTitle("Calibrate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
