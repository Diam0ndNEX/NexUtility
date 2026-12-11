import SwiftUI
import UIKit
import NexCore
import NexUI

/// Device › Touch and Pencil Test.
public enum TouchTestTool {
    public static let id = "device.touch"
    public static let info = ToolInfo(
        id: id, title: "Touch and Pencil Test",
        subtitle: "Find dead zones, count multitouch points, check Apple Pencil pressure, tilt, hover and squeeze",
        symbol: "hand.tap", category: .device,
        keywords: ["touchscreen", "digitizer", "dead zone", "multitouch", "fingers", "apple pencil", "pencil pro",
                   "pressure", "tilt", "hover", "squeeze", "barrel roll", "stylus"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { TouchTestView() } }
}

/// Which cells of the touch grid were touched. Pure, so tests can check the coverage math.
public struct TouchGrid: Equatable, Sendable {
    public let columns: Int
    public let rows: Int
    public private(set) var touched: Set<Int> = []

    public init(size: CGSize, cell: CGFloat = 44) {
        columns = max(Int((size.width / cell).rounded()), 1)
        rows = max(Int((size.height / cell).rounded()), 1)
    }

    public var total: Int { columns * rows }
    public var isComplete: Bool { touched.count >= total }
    public var fraction: Double { Double(touched.count) / Double(max(total, 1)) }

    public func index(at point: CGPoint, in size: CGSize) -> Int? {
        guard size.width > 0, size.height > 0, point.x >= 0, point.y >= 0, point.x < size.width, point.y < size.height else { return nil }
        let c = min(Int(point.x / size.width * CGFloat(columns)), columns - 1)
        let r = min(Int(point.y / size.height * CGFloat(rows)), rows - 1)
        return r * columns + c
    }

    @discardableResult
    public mutating func touch(_ point: CGPoint, in size: CGSize) -> Bool {
        guard let i = index(at: point, in: size) else { return false }
        return touched.insert(i).inserted
    }

    public func rect(_ i: Int, in size: CGSize) -> CGRect {
        let w = size.width / CGFloat(columns), h = size.height / CGFloat(rows)
        return CGRect(x: CGFloat(i % columns) * w, y: CGFloat(i / columns) * h, width: w, height: h)
    }
}

enum TouchMode: String, Identifiable {
    case grid, multitouch, pencil
    var id: String { rawValue }
}

struct TouchTestView: View {
    @State private var mode: TouchMode?
    @State private var lastGridResult = ""
    @State private var maxTouches = 0
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        DevicePage {
            choice(.grid, "Dead zone grid", "Paint every square with your finger. Squares that won't turn green point to a dead zone.", "square.grid.4x3.fill")
            choice(.multitouch, "Multitouch", "Put down as many fingers as you can. Each one gets a numbered circle.", "hand.raised.fingers.spread")
            if isPad {
                choice(.pencil, "Apple Pencil", "Draw to see pressure, tilt, angle and barrel roll. Hover above the glass, squeeze or double-tap the Pencil.", "applepencil.tip")
            }
            if !lastGridResult.isEmpty || maxTouches > 0 {
                DeviceCard("Results", symbol: "checklist") {
                    if !lastGridResult.isEmpty { InfoLine("Grid", lastGridResult) }
                    if maxTouches > 0 { InfoLine("Most fingers at once", "\(maxTouches)") }
                }
            }
        }
        .verdictBar(TouchTestTool.id, note: [lastGridResult, maxTouches > 0 ? "\(maxTouches) touch points" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .fullScreenCover(item: $mode) { m in
            switch m {
            case .grid: TouchGridView { lastGridResult = $0 }
            case .multitouch: MultitouchView { maxTouches = max(maxTouches, $0) }
            case .pencil: PencilTestView()
            }
        }
    }

    private func choice(_ m: TouchMode, _ title: String, _ detail: String, _ symbol: String) -> some View {
        Button { mode = m } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2).frame(width: 36).foregroundStyle(ToolCategory.device.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct TouchGridView: View {
    let onFinish: (String) -> Void
    @State private var grid: TouchGrid?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Canvas { ctx, _ in
                guard let grid else { return }
                for i in 0..<grid.total {
                    let r = grid.rect(i, in: size).insetBy(dx: 1, dy: 1)
                    ctx.fill(Path(r), with: .color(grid.touched.contains(i) ? .green.opacity(0.85) : .white.opacity(0.08)))
                }
            }
            .background(.black)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                if grid == nil { grid = TouchGrid(size: size) }
                if grid?.touch(v.location, in: size) == true, grid?.isComplete == true {
                    Haptics.success()
                }
            })
            .onAppear { grid = TouchGrid(size: size) }
            .overlay(alignment: .center) {
                if let grid {
                    VStack(spacing: 10) {
                        Text(grid.isComplete ? "All squares touched" : "\(grid.touched.count) of \(grid.total)")
                            .font(.headline)
                        HStack {
                            Button("Reset") { self.grid = TouchGrid(size: size) }
                            Button("Done") { finish(grid) }.buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(14)
                    .glassEffect(in: RoundedRectangle(cornerRadius: 18))
                    .opacity(grid.touched.isEmpty || grid.isComplete ? 1 : 0.35)
                }
            }
        }
        .ignoresSafeArea()
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
    }

    private func finish(_ grid: TouchGrid) {
        onFinish(grid.isComplete ? "All \(grid.total) squares touched" : "\(grid.touched.count) of \(grid.total) squares touched")
        dismiss()
    }
}

// MARK: - Multitouch

struct MultitouchView: View {
    let onMax: (Int) -> Void
    @State private var points: [CGPoint] = []
    @State private var maxCount = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TouchCaptureView { pts in
                points = pts
                if pts.count > maxCount { maxCount = pts.count; onMax(maxCount); Haptics.tap() }
            }
            .ignoresSafeArea()
            Canvas { ctx, _ in
                for (i, p) in points.enumerated() {
                    let r = CGRect(x: p.x - 44, y: p.y - 44, width: 88, height: 88)
                    ctx.stroke(Path(ellipseIn: r), with: .color(.cyan), lineWidth: 3)
                    ctx.draw(Text("\(i + 1)").font(.title.bold()).foregroundStyle(.white), at: CGPoint(x: p.x, y: p.y - 66))
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            VStack {
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(.glass)
                }
                Spacer()
                Text("\(points.count) now · \(maxCount) most")
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassEffect(in: .capsule)
                    .allowsHitTesting(false)
            }
            .padding()
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
    }
}

/// UIKit view that reports every active touch (SwiftUI gestures only see one).
struct TouchCaptureView: UIViewRepresentable {
    let onChange: ([CGPoint]) -> Void
    func makeUIView(context: Context) -> TouchCaptureUIView {
        let v = TouchCaptureUIView()
        v.onChange = onChange
        return v
    }
    func updateUIView(_ v: TouchCaptureUIView, context: Context) { v.onChange = onChange }
}

final class TouchCaptureUIView: UIView {
    var onChange: (([CGPoint]) -> Void)?
    private var active: [ObjectIdentifier: CGPoint] = [:]
    private var order: [ObjectIdentifier] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError() }

    private func update(_ touches: Set<UITouch>, ended: Bool) {
        for t in touches {
            let key = ObjectIdentifier(t)
            if ended {
                active[key] = nil
                order.removeAll { $0 == key }
            } else {
                if active[key] == nil { order.append(key) }
                active[key] = t.location(in: self)
            }
        }
        onChange?(order.compactMap { active[$0] })
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: false) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: false) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: true) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches, ended: true) }
}

// MARK: - Apple Pencil

struct PencilReading: Equatable {
    var force: CGFloat = 0
    var maxForce: CGFloat = 0
    var altitude: CGFloat = 0     // radians, 0 = flat, π/2 = upright
    var azimuth: CGFloat = 0      // radians
    var roll: CGFloat = 0         // radians (Pencil Pro barrel roll)
    var hoverHeight: CGFloat?     // 0...1 when hovering
    var lastEvent = ""
}

struct PencilTestView: View {
    @State private var reading = PencilReading()
    @State private var clearToken = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .top) {
            PencilCanvas(reading: $reading, clearToken: clearToken)
                .ignoresSafeArea()
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: "Pressure %.0f %%", reading.maxForce > 0 ? reading.force / reading.maxForce * 100 : 0))
                    Text(String(format: "Tilt %.0f°  ·  Direction %.0f°", 90 - reading.altitude * 180 / .pi, reading.azimuth * 180 / .pi))
                    Text(String(format: "Barrel roll %.0f°", reading.roll * 180 / .pi))
                    Text(reading.hoverHeight.map { String(format: "Hover %.0f %% of range", $0 * 100) } ?? "Not hovering")
                    if !reading.lastEvent.isEmpty { Text(reading.lastEvent).foregroundStyle(.cyan) }
                }
                .font(.callout.monospacedDigit())
                .padding(12)
                .glassEffect(in: RoundedRectangle(cornerRadius: 16))
                Spacer()
                HStack {
                    Button("Clear") { clearToken += 1 }
                    Button("Done") { dismiss() }
                }
                .buttonStyle(.glass)
            }
            .padding()
        }
        .statusBarHidden()
    }
}

struct PencilCanvas: UIViewRepresentable {
    @Binding var reading: PencilReading
    let clearToken: Int

    func makeUIView(context: Context) -> PencilCanvasView {
        let v = PencilCanvasView()
        v.onReading = { reading = $0 }
        return v
    }

    func updateUIView(_ v: PencilCanvasView, context: Context) {
        v.onReading = { reading = $0 }
        if v.clearToken != clearToken { v.clearToken = clearToken; v.clear() }
    }
}

/// Draws strokes whose width follows pressure; reports Pencil readings, hover, squeeze and double tap.
final class PencilCanvasView: UIView, UIPencilInteractionDelegate {
    var onReading: ((PencilReading) -> Void)?
    var clearToken = 0
    private var reading = PencilReading()
    private var segments: [(CGPoint, CGPoint, CGFloat, UIColor)] = []
    private var last: CGPoint?
    private var hoverPoint: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = false
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        addGestureRecognizer(hover)
        let pencil = UIPencilInteraction(delegate: self)
        addInteraction(pencil)
    }
    required init?(coder: NSCoder) { fatalError() }

    func clear() { segments.removeAll(); setNeedsDisplay() }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            reading.hoverHeight = g.zOffset
            hoverPoint = g.location(in: self)
        default:
            reading.hoverHeight = nil
            hoverPoint = nil
        }
        onReading?(reading)
        setNeedsDisplay()
    }

    private func handle(_ touches: Set<UITouch>, event: UIEvent?) {
        guard let touch = touches.first else { return }
        let all = event?.coalescedTouches(for: touch) ?? [touch]
        for t in all {
            let p = t.location(in: self)
            let isPencil = t.type == .pencil
            let width = isPencil ? max(t.force / max(t.maximumPossibleForce, 0.01), 0.05) * 14 : 6
            let color: UIColor = isPencil ? .systemCyan : .systemOrange
            if let last { segments.append((last, p, width, color)) }
            last = p
            if isPencil {
                reading.force = t.force
                reading.maxForce = t.maximumPossibleForce
                reading.altitude = t.altitudeAngle
                reading.azimuth = t.azimuthAngle(in: self)
                reading.roll = t.rollAngle
            } else {
                reading.lastEvent = "Finger touch (use the Pencil for readings)"
            }
        }
        onReading?(reading)
        setNeedsDisplay()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { last = touches.first?.location(in: self); handle(touches, event: event) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { handle(touches, event: event) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { last = nil }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { last = nil }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        reading.lastEvent = "Double-tap received"
        onReading?(reading)
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        if squeeze.phase == .ended {
            reading.lastEvent = "Squeeze received"
            onReading?(reading)
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setLineCap(.round)
        for (a, b, w, c) in segments {
            ctx.setStrokeColor(c.cgColor)
            ctx.setLineWidth(w)
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.strokePath()
        }
        if let p = hoverPoint, let h = reading.hoverHeight {
            let r = 8 + h * 30
            ctx.setStrokeColor(UIColor.systemCyan.withAlphaComponent(0.6).cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
    }
}
