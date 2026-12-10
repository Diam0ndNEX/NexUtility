import SwiftUI
import CoreMotion
import NexCore
import NexUI

/// Device › AirPods Head Tracking.
public enum HeadTrackingTool {
    public static let id = "device.head-tracking"
    public static let info = ToolInfo(
        id: id, title: "AirPods Head Tracking",
        subtitle: "Live head orientation from AirPods Pro, AirPods Max or AirPods 3 and later",
        symbol: "airpodspro", category: .device,
        keywords: ["airpods", "head tracking", "spatial audio", "headphone motion", "beats", "gyroscope", "orientation"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { HeadTrackingView() } }
}

@MainActor
@Observable
final class HeadTracker: NSObject, CMHeadphoneMotionManagerDelegate {
    @ObservationIgnored private let manager = CMHeadphoneMotionManager()
    var connected = false
    var pitch = 0.0
    var roll = 0.0
    var yaw = 0.0
    var updates = 0
    var error: String?
    var available: Bool { manager.isDeviceMotionAvailable }
    var denied: Bool { CMHeadphoneMotionManager.authorizationStatus() == .denied || CMHeadphoneMotionManager.authorizationStatus() == .restricted }

    func start() {
        guard manager.isDeviceMotionAvailable else { return }
        manager.delegate = self
        manager.startDeviceMotionUpdates(to: .main) { [weak self] m, err in
            guard let self else { return }
            if let err { self.error = err.localizedDescription; return }
            guard let m else { return }
            self.connected = true
            self.pitch = m.attitude.pitch
            self.roll = m.attitude.roll
            self.yaw = m.attitude.yaw
            self.updates += 1
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }

    nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in self.connected = true }
    }

    nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in self.connected = false }
    }
}

struct HeadTrackingView: View {
    @State private var tracker = HeadTracker()

    var body: some View {
        DevicePage {
            if !tracker.available {
                UnavailableNote(title: "Head tracking isn't available", reason: "iOS reports no headphone motion support on this device.", symbol: "airpodspro")
            } else if tracker.denied {
                UnavailableNote(title: "Motion & Fitness access is off", reason: "Allow it in Settings › Privacy & Security › Motion & Fitness › NexUtility.", symbol: "hand.raised")
            } else {
                ZStack {
                    Circle().fill(Color(uiColor: .secondarySystemGroupedBackground)).frame(width: 240, height: 240)
                    Image(systemName: "face.smiling")
                        .font(.system(size: 130, weight: .thin))
                        .foregroundStyle(tracker.connected ? ToolCategory.device.tint : .secondary)
                        .rotation3DEffect(.radians(-tracker.yaw), axis: (x: 0, y: 1, z: 0))
                        .rotation3DEffect(.radians(tracker.pitch), axis: (x: 1, y: 0, z: 0))
                        .rotationEffect(.radians(tracker.roll))
                        .animation(.linear(duration: 0.05), value: tracker.updates)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical)
                if tracker.connected {
                    TileGrid(minWidth: 110) {
                        StatTile(title: "Yaw (turn)", symbol: "arrow.left.and.right", value: deg(tracker.yaw), tint: .blue)
                        StatTile(title: "Pitch (nod)", symbol: "arrow.up.and.down", value: deg(tracker.pitch), tint: .green)
                        StatTile(title: "Roll (tilt)", symbol: "arrow.clockwise", value: deg(tracker.roll), tint: .orange)
                    }
                    Text("Turn, nod and tilt your head: the face should follow smoothly.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Label("Put in AirPods Pro, AirPods Max, AirPods (3rd generation or later) or supported Beats and play nothing; tracking starts as soon as they connect.", systemImage: "airpodspro")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if let e = tracker.error { ErrorText(e) }
        }
        .verdictBar(HeadTrackingTool.id)
        .onAppear { if !DemoMode.isActive { tracker.start() } }
        .onDisappear { tracker.stop() }
    }

    private func deg(_ r: Double) -> String { String(format: "%.0f°", r * 180 / .pi) }
}
