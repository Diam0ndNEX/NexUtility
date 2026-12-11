import SwiftUI
import UIKit
import Metal
import QuartzCore
import NexCore
import NexUI

/// Device › Display Test.
public enum DisplayTestTool {
    public static let id = "device.display"
    public static let info = ToolInfo(
        id: id, title: "Display Test",
        subtitle: "Dead pixels, color banding, brightness, HDR peak and the real refresh rate",
        symbol: "rectangle.inset.filled", category: .device,
        keywords: ["screen", "dead pixel", "stuck pixel", "burn in", "banding", "gradient", "uniformity", "brightness",
                   "hdr", "edr", "nits", "refresh rate", "120hz", "promotion", "fps", "oled"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { DisplayTestView() } }
}

enum DisplayPattern: String, Identifiable, CaseIterable {
    case solids, gradients, grid, hdr, refresh
    var id: String { rawValue }
    var title: String {
        switch self {
        case .solids: "Solid Colors"
        case .gradients: "Gradients"
        case .grid: "Sharpness Grid"
        case .hdr: "HDR Peak"
        case .refresh: "Refresh Rate"
        }
    }
    var detail: String {
        switch self {
        case .solids: "Full-screen black, white, red, green, blue and gray. Look for dead or stuck pixels, tint and burn-in. Tap to step through."
        case .gradients: "Smooth ramps. Visible steps mean banding."
        case .grid: "1-pixel lines and checkerboards. They should look even, without moiré or blur."
        case .hdr: "Compares normal white with HDR white at the brightest level the screen allows right now."
        case .refresh: "Measures the frames per second the screen really delivers, with a moving bar to judge smoothness."
        }
    }
    var symbol: String {
        switch self {
        case .solids: "square.fill"
        case .gradients: "square.bottomhalf.filled"
        case .grid: "squareshape.split.3x3"
        case .hdr: "sun.max.fill"
        case .refresh: "speedometer"
        }
    }
}

struct DisplayTestView: View {
    @State private var showing: DisplayPattern?
    @State private var brightness: Double = 0.5
    @State private var originalBrightness: Double?

    var body: some View {
        DevicePage {
            ForEach(DisplayPattern.allCases) { p in
                Button { showing = p } label: {
                    HStack(spacing: 14) {
                        Image(systemName: p.symbol).font(.title2).frame(width: 36).foregroundStyle(ToolCategory.device.tint)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.title).font(.headline)
                            Text(p.detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            DeviceCard("Brightness", symbol: "sun.min") {
                Slider(value: $brightness, in: 0...1) {
                    Text("Brightness")
                } minimumValueLabel: { Image(systemName: "sun.min") } maximumValueLabel: { Image(systemName: "sun.max") }
                    .onChange(of: brightness) { ScreenInfo.screen?.brightness = CGFloat(brightness) }
                Text("Drag to check that brightness changes smoothly without flicker. Your previous level comes back when you leave.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .verdictBar(DisplayTestTool.id)
        .fullScreenCover(item: $showing) { p in
            switch p {
            case .solids: SolidColorsView()
            case .gradients: GradientsView()
            case .grid: SharpnessGridView()
            case .hdr: HDRPeakView()
            case .refresh: RefreshRateView()
            }
        }
        .onAppear {
            let b = Double(ScreenInfo.screen?.brightness ?? 0.5)
            originalBrightness = b
            brightness = b
        }
        .onDisappear {
            if let originalBrightness { ScreenInfo.screen?.brightness = CGFloat(originalBrightness) }
        }
    }
}

/// Close button and hint shown over full-screen patterns; fades after a moment.
struct PatternChrome: View {
    let hint: String
    @Environment(\.dismiss) private var dismiss
    @State private var visible = true

    var body: some View {
        VStack {
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).padding(12)
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Close")
            }
            Spacer()
            if visible {
                Text(hint)
                    .font(.footnote)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glassEffect(in: .capsule)
                    .transition(.opacity)
            }
        }
        .padding()
        .opacity(visible ? 1 : 0.15)
        .task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation { visible = false }
        }
    }
}

struct SolidColorsView: View {
    static let colors: [(String, Color)] = [
        ("Black", .black), ("White", .white), ("Red", Color(red: 1, green: 0, blue: 0)),
        ("Green", Color(red: 0, green: 1, blue: 0)), ("Blue", Color(red: 0, green: 0, blue: 1)),
        ("Gray 50 %", Color(white: 0.5)), ("Gray 10 %", Color(white: 0.1)),
    ]
    @State private var index = 0

    var body: some View {
        Self.colors[index].1
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { index = (index + 1) % Self.colors.count }
            .overlay { PatternChrome(hint: "\(Self.colors[index].0) · tap for next color") }
            .id(index)
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
    }
}

struct GradientsView: View {
    @State private var index = 0
    private let ramps: [(String, [Color])] = [
        ("Gray", [.black, .white]), ("Red", [.black, .red]), ("Green", [.black, Color(red: 0, green: 1, blue: 0)]),
        ("Blue", [.black, .blue]), ("Hue", [.red, .yellow, .green, .cyan, .blue, .purple, .red]),
    ]

    var body: some View {
        LinearGradient(colors: ramps[index].1, startPoint: .leading, endPoint: .trailing)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { index = (index + 1) % ramps.count }
            .overlay { PatternChrome(hint: "\(ramps[index].0) ramp · tap for next") }
            .id(index)
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
    }
}

struct SharpnessGridView: View {
    @State private var checker = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        Canvas { ctx, size in
            let px = 1 / scale
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            if checker {
                let cell = px * 2
                var path = Path()
                var y: CGFloat = 0
                var row = 0
                while y < size.height {
                    var x: CGFloat = row % 2 == 0 ? 0 : cell
                    while x < size.width { path.addRect(CGRect(x: x, y: y, width: cell, height: cell)); x += cell * 2 }
                    y += cell; row += 1
                }
                ctx.fill(path, with: .color(.white))
            } else {
                var path = Path()
                var x: CGFloat = 0
                while x < size.width { path.addRect(CGRect(x: x, y: 0, width: px, height: size.height)); x += px * 2 }
                ctx.fill(path, with: .color(.white))
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { checker.toggle() }
        .overlay { PatternChrome(hint: checker ? "Checkerboard · tap for lines" : "1-pixel lines · tap for checkerboard") }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }
}

// MARK: - HDR

struct HDRPeakView: View {
    @State private var headroom: Double = 1
    @State private var current: Double = 1
    @State private var potential: Double = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 20) {
                Spacer(minLength: 60)
                HStack(spacing: 16) {
                    VStack {
                        EDRPatch(level: 1).frame(maxWidth: .infinity).frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 16))
                        Text("Normal white").font(.caption).foregroundStyle(.white.opacity(0.8))
                    }
                    VStack {
                        EDRPatch(level: headroom).frame(maxWidth: .infinity).frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 16))
                        Text(String(format: "HDR white %.1f×", headroom)).font(.caption).foregroundStyle(.white.opacity(0.8))
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    if potential > 1.01 {
                        Slider(value: $headroom, in: 1...max(potential, 1.01))
                        Text(String(format: "Headroom now %.1f×, up to %.1f× on this screen. The right patch should look clearly brighter than the left; outdoors or at low brightness iOS gives more or less headroom.", current, potential))
                    } else {
                        Text("This screen reports no HDR headroom right now. Turn brightness down a little or check that Low Power Mode is off, then reopen.")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.85))
                .padding()
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                Spacer()
            }
            .padding()
            PatternChrome(hint: "HDR peak")
        }
        .statusBarHidden()
        .task {
            while !Task.isCancelled {
                if let s = ScreenInfo.screen {
                    current = Double(s.currentEDRHeadroom)
                    potential = Double(s.potentialEDRHeadroom)
                    if headroom <= 1.0001 { headroom = max(current, 1) }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}

/// A patch of white at `level` × SDR white, drawn by Metal in extended linear Display P3 so the screen can
/// show it brighter than normal white (EDR).
struct EDRPatch: UIViewRepresentable {
    let level: Double
    func makeUIView(context: Context) -> EDRView { EDRView() }
    func updateUIView(_ view: EDRView, context: Context) { view.level = level }
}

final class EDRView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private let device = MTLCreateSystemDefaultDevice()
    private lazy var queue = device?.makeCommandQueue()
    var level: Double = 1 { didSet { if level != oldValue { draw() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        metalLayer.wantsExtendedDynamicRangeContent = true
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? traitCollection.displayScale
        metalLayer.drawableSize = CGSize(width: max(bounds.width * scale, 1), height: max(bounds.height * scale, 1))
        draw()
    }

    private func draw() {
        guard bounds.width > 0, let queue, let drawable = metalLayer.nextDrawable() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: level, green: level, blue: level, alpha: 1)
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

// MARK: - Refresh rate

/// Measures real frame delivery with a CADisplayLink asking for the highest rate.
@MainActor
final class FrameRateMeter: NSObject {
    private var link: CADisplayLink?
    private var stamps: [CFTimeInterval] = []
    var onUpdate: ((Double, Double) -> Void)?   // (fps, worst frame ms)

    func start(preferred: Float) {
        stop()
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(preferred, 30), maximum: preferred, preferred: preferred)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        stamps.removeAll()
    }

    @objc private func frame(_ link: CADisplayLink) {
        stamps.append(link.timestamp)
        if let first = stamps.first, link.timestamp - first >= 1 {
            let r = FrameStats.measure(stamps)
            onUpdate?(r.fps, r.worstMs)
            stamps = [link.timestamp]
        }
    }
}

public enum FrameStats {
    /// Frames per second and the longest frame (ms) from display-link timestamps.
    public static func measure(_ stamps: [CFTimeInterval]) -> (fps: Double, worstMs: Double) {
        guard stamps.count >= 2, let first = stamps.first, let last = stamps.last, last > first else { return (0, 0) }
        let fps = Double(stamps.count - 1) / (last - first)
        var worst = 0.0
        for i in 1..<stamps.count { worst = max(worst, stamps[i] - stamps[i - 1]) }
        return (fps, worst * 1000)
    }
}

struct RefreshRateView: View {
    @State private var meter = FrameRateMeter()
    @State private var fps: Double = 0
    @State private var worst: Double = 0
    @State private var target: Float = 120
    @State private var history: [Double] = []

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 24) {
                Spacer(minLength: 60)
                Text(fps > 0 ? String(format: "%.0f fps", fps) : "Measuring…")
                    .font(.system(size: 64, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                Text(String(format: "Longest frame %.1f ms · screen max %d Hz", worst, ScreenInfo.maxFPS))
                    .font(.footnote).foregroundStyle(.white.opacity(0.7))
                Picker("Target", selection: $target) {
                    Text("120 Hz").tag(Float(120))
                    Text("60 Hz").tag(Float(60))
                    Text("30 Hz").tag(Float(30))
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 360)
                TimelineView(.animation) { context in
                    Canvas { ctx, size in
                        let t = context.date.timeIntervalSinceReferenceDate
                        let w: CGFloat = 36
                        let x = CGFloat((t * 0.6).truncatingRemainder(dividingBy: 1)) * (size.width + w) - w
                        ctx.fill(Path(roundedRect: CGRect(x: x, y: 0, width: w, height: size.height), cornerRadius: 6), with: .color(.cyan))
                    }
                }
                .frame(height: 80)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                Text(explanation).font(.footnote).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                Spacer()
            }
            .padding()
            PatternChrome(hint: "Refresh rate")
        }
        .statusBarHidden()
        .onAppear {
            meter.onUpdate = { f, w in fps = f; worst = w; history.append(f) }
            meter.start(preferred: target)
        }
        .onChange(of: target) { meter.start(preferred: target) }
        .onDisappear { meter.stop() }
    }

    private var explanation: String {
        if ScreenInfo.maxFPS >= 120 && target == 120 && fps > 0 && fps < 90 {
            return "This screen supports 120 Hz but delivered about \(Int(fps.rounded())) fps. Low Power Mode and Limit Frame Rate (Accessibility › Motion) cap it at 60 Hz."
        }
        return "ProMotion screens slow down when nothing moves to save battery; the moving bar keeps the rate up while measuring."
    }
}
