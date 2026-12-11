import SwiftUI
import UIKit
import ARKit
import CoreImage
import CoreImage.CIFilterBuiltins
import NexCore
import NexUI

/// Device › LiDAR Test.
public enum LiDARTestTool {
    public static let id = "device.lidar"
    public static let info = ToolInfo(
        id: id, title: "LiDAR Test",
        subtitle: "Live depth map from the LiDAR scanner with distance at the center and range check",
        symbol: "camera.metering.matrix", category: .device,
        keywords: ["lidar", "depth", "scanner", "tof", "distance", "range", "3d", "arkit", "scene depth"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { LiDARTestView() } }
}

/// Depth statistics from a buffer of meters; pure for tests.
public struct DepthStats: Equatable, Sendable {
    public var center: Float
    public var nearest: Float
    public var farthest: Float
    public var validFraction: Double

    public static func compute(_ values: UnsafeBufferPointer<Float32>, width: Int, height: Int) -> DepthStats {
        var lo = Float.greatestFiniteMagnitude, hi: Float = 0, valid = 0
        for v in values where v.isFinite && v > 0 {
            lo = min(lo, v); hi = max(hi, v); valid += 1
        }
        let c = values.isEmpty ? 0 : values[min((height / 2) * width + width / 2, values.count - 1)]
        return DepthStats(center: c.isFinite ? c : 0, nearest: valid > 0 ? lo : 0, farthest: hi,
                          validFraction: values.isEmpty ? 0 : Double(valid) / Double(values.count))
    }
}

@MainActor
@Observable
final class LiDARModel: NSObject, ARSessionDelegate {
    @ObservationIgnored let session = ARSession()
    @ObservationIgnored private let context = CIContext()
    @ObservationIgnored private var lastFrame: TimeInterval = 0
    var image: CGImage?
    var stats: DepthStats?
    var maxSeen: Float = 0
    var error: String?

    static var supported: Bool { ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) }

    func start() {
        guard Self.supported else { return }
        let config = ARWorldTrackingConfiguration()
        config.frameSemantics = [.sceneDepth]
        session.delegate = self
        session.run(config)
    }

    func stop() { session.pause() }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard let depth = frame.sceneDepth?.depthMap else { return }
        let time = frame.timestamp
        MainActor.assumeIsolated {
            guard time - lastFrame > 0.1 else { return }
            lastFrame = time
            process(depth)
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let text = error.localizedDescription
        Task { @MainActor in self.error = text }
    }

    private func process(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        if let base = CVPixelBufferGetBaseAddress(buffer), rowBytes == w * MemoryLayout<Float32>.size {
            let ptr = base.assumingMemoryBound(to: Float32.self)
            let s = DepthStats.compute(UnsafeBufferPointer(start: ptr, count: w * h), width: w, height: h)
            stats = s
            maxSeen = max(maxSeen, s.farthest)
        }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        // Near = warm, far = cool: scale 0...5 m into 0...1, then false color.
        let input = CIImage(cvPixelBuffer: buffer)
        let scale = CIFilter.colorMatrix()
        scale.inputImage = input
        scale.rVector = CIVector(x: 0.2, y: 0, z: 0, w: 0)
        scale.gVector = CIVector(x: 0.2, y: 0, z: 0, w: 0)
        scale.bVector = CIVector(x: 0.2, y: 0, z: 0, w: 0)
        scale.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        let color = CIFilter.falseColor()
        color.inputImage = scale.outputImage
        color.color0 = CIColor(red: 1, green: 0.35, blue: 0.1)
        color.color1 = CIColor(red: 0.1, green: 0.2, blue: 0.9)
        guard let out = color.outputImage?.oriented(.right) else { return }
        image = context.createCGImage(out, from: out.extent)
    }
}

struct LiDARTestView: View {
    @State private var model = LiDARModel()

    var body: some View {
        DevicePage {
            if !LiDARModel.supported {
                UnavailableNote(title: "No LiDAR scanner",
                                reason: DeviceCatalog.isSimulator ? "The Simulator has no LiDAR. Run this on an iPhone Pro or iPad Pro." : "This device has no LiDAR scanner (only Pro iPhones and iPads do).",
                                symbol: "camera.metering.matrix")
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 20).fill(.black)
                    if let image = model.image {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                        Image(systemName: "plus").font(.title).foregroundStyle(.white)
                    } else {
                        ProgressView("Starting LiDAR…").tint(.white).foregroundStyle(.white)
                    }
                }
                .aspectRatio(3 / 4, contentMode: .fit)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                if let s = model.stats {
                    TileGrid(minWidth: 140) {
                        StatTile(title: "Center", symbol: "scope", value: String(format: "%.2f m", s.center), tint: .orange)
                        StatTile(title: "Nearest", symbol: "arrow.down.to.line", value: String(format: "%.2f m", s.nearest), tint: .red)
                        StatTile(title: "Farthest", symbol: "arrow.up.to.line", value: String(format: "%.2f m", s.farthest), tint: .blue)
                        StatTile(title: "Coverage", symbol: "square.grid.3x3.fill", value: percentText(s.validFraction), detail: "Pixels with depth", tint: .green)
                    }
                    Text(String(format: "Farthest seen this session: %.1f m. LiDAR reaches about 5 m; aim at a wall and walk back to check the range.", model.maxSeen))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let e = model.error { ErrorText(e) }
            }
        }
        .verdictBar(LiDARTestTool.id, note: model.maxSeen > 0 ? String(format: "Range up to %.1f m", model.maxSeen) : "")
        .onAppear { if !DemoMode.isActive { model.start() } }
        .onDisappear { model.stop() }
    }
}
