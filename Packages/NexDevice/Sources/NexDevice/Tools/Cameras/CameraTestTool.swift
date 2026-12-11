import SwiftUI
import UIKit
import AVFoundation
import NexCore
import NexUI

/// Device › Camera Test.
public enum CameraTestTool {
    public static let id = "device.cameras"
    public static let info = ToolInfo(
        id: id, title: "Camera Test",
        subtitle: "Opens every camera with lens details, autofocus, flash and torch checks",
        symbol: "camera", category: .device,
        keywords: ["camera", "lens", "wide", "ultra wide", "telephoto", "front camera", "selfie", "truedepth", "focus",
                   "autofocus", "flash", "torch", "zoom", "megapixels", "aperture"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { CameraTestView() } }
}

struct CameraInfo: Identifiable, Hashable {
    let id: String
    let name: String
    let position: AVCaptureDevice.Position
    let type: AVCaptureDevice.DeviceType

    var positionTitle: String {
        switch position {
        case .front: "Front"
        case .back: "Back"
        default: "External"
        }
    }

    static func discover() -> [CameraInfo] {
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera,
                                                    .builtInTrueDepthCamera, .builtInLiDARDepthCamera, .external]
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: nil, position: .unspecified)
        return session.devices.map { CameraInfo(id: $0.uniqueID, name: $0.localizedName, position: $0.position, type: $0.deviceType) }
    }
}

/// Runs one capture session for the preview. All session work happens on its own queue.
final class CameraSessionController: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "nex.camera.session")
    private(set) var device: AVCaptureDevice?

    func use(_ id: String, completion: @escaping @Sendable (AVCaptureDevice?) -> Void) {
        queue.async {
            self.session.beginConfiguration()
            for input in self.session.inputs { self.session.removeInput(input) }
            var chosen: AVCaptureDevice?
            if let d = AVCaptureDevice(uniqueID: id), let input = try? AVCaptureDeviceInput(device: d), self.session.canAddInput(input) {
                self.session.addInput(input)
                chosen = d
            }
            self.session.sessionPreset = .high
            self.session.commitConfiguration()
            self.device = chosen
            if !self.session.isRunning { self.session.startRunning() }
            completion(chosen)
        }
    }

    func stop() {
        queue.async {
            if let d = self.device, d.hasTorch, d.torchMode == .on, (try? d.lockForConfiguration()) != nil {
                d.torchMode = .off
                d.unlockForConfiguration()
            }
            self.session.stopRunning()
        }
    }

    func setTorch(_ on: Bool) {
        queue.async {
            guard let d = self.device, d.hasTorch, (try? d.lockForConfiguration()) != nil else { return }
            d.torchMode = on ? .on : .off
            d.unlockForConfiguration()
        }
    }

    /// Focus and expose at a point in device coordinates (0...1).
    func focus(at point: CGPoint) {
        queue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            if d.isFocusPointOfInterestSupported, d.isFocusModeSupported(.autoFocus) {
                d.focusPointOfInterest = point
                d.focusMode = .autoFocus
            }
            if d.isExposurePointOfInterestSupported, d.isExposureModeSupported(.autoExpose) {
                d.exposurePointOfInterest = point
                d.exposureMode = .autoExpose
            }
            d.unlockForConfiguration()
        }
    }

    func zoom(_ factor: CGFloat) {
        queue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            d.videoZoomFactor = min(max(factor, d.minAvailableVideoZoomFactor), min(d.maxAvailableVideoZoomFactor, 15))
            d.unlockForConfiguration()
        }
    }
}

struct CameraTestView: View {
    @State private var cameras: [CameraInfo] = []
    @State private var selected: String?
    @State private var details: [InfoRow] = []
    @State private var authorization = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var controller = CameraSessionController()
    @State private var torch = false
    @State private var hasTorch = false
    @State private var zoom: CGFloat = 1
    @State private var maxZoom: CGFloat = 1
    @State private var tested: Set<String> = []

    var body: some View {
        DevicePage {
            if authorization == .denied || authorization == .restricted {
                UnavailableNote(title: "Camera access is off", reason: "Allow it in Settings › Privacy & Security › Camera › NexUtility.", symbol: "camera.fill")
            } else if cameras.isEmpty {
                UnavailableNote(title: "No cameras found", reason: DeviceCatalog.isSimulator ? "The Simulator has no cameras. Run this on the device." : "iOS reports no cameras. That points to a hardware or permission problem.", symbol: "camera")
            } else {
                Picker("Camera", selection: $selected) {
                    ForEach(cameras) { c in Text("\(c.positionTitle) · \(c.name)").tag(Optional(c.id)) }
                }
                .pickerStyle(.menu)
                if authorization == .authorized {
                    CameraPreview(session: controller.session) { controller.focus(at: $0) }
                        .aspectRatio(3 / 4, contentMode: .fit)
                        .frame(maxWidth: 520)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(alignment: .bottom) {
                            Text("Tap to focus").font(.caption).padding(6).glassEffect(in: .capsule).padding(8)
                        }
                    HStack {
                        if hasTorch {
                            Toggle(isOn: $torch) { Label("Torch", systemImage: torch ? "flashlight.on.fill" : "flashlight.off.fill") }
                                .toggleStyle(.button)
                        }
                        if maxZoom > 1.01 {
                            Slider(value: $zoom, in: 1...maxZoom) { Text("Zoom") }
                            Text(String(format: "%.1f×", zoom)).monospacedDigit()
                        }
                    }
                }
                DeviceCard("Lens details", symbol: "camera.aperture") {
                    ForEach(details) { InfoLine($0.label, $0.value) }
                }
                Text("Cameras opened: \(tested.count) of \(cameras.count)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .verdictBar(CameraTestTool.id, note: cameras.isEmpty ? "" : "\(tested.count) of \(cameras.count) cameras opened")
        .task {
            cameras = CameraInfo.discover()
            if authorization == .notDetermined, !DemoMode.isActive {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                authorization = AVCaptureDevice.authorizationStatus(for: .video)
            }
            if selected == nil { selected = cameras.first { $0.position == .back }?.id ?? cameras.first?.id }
        }
        .onChange(of: selected) { open() }
        .onChange(of: torch) { controller.setTorch(torch) }
        .onChange(of: zoom) { controller.zoom(zoom) }
        .onDisappear { controller.stop() }
    }

    private func open() {
        guard let id = selected, authorization == .authorized else {
            if let id = selected, let d = AVCaptureDevice(uniqueID: id) { details = Self.describe(d) }
            return
        }
        torch = false
        zoom = 1
        controller.use(id) { device in
            Task { @MainActor in
                guard let device else { details = [InfoRow("Status", "Couldn't open this camera")]; return }
                details = Self.describe(device)
                hasTorch = device.hasTorch
                maxZoom = min(device.maxAvailableVideoZoomFactor, 15)
                tested.insert(id)
            }
        }
    }

    static func describe(_ d: AVCaptureDevice) -> [InfoRow] {
        var rows: [InfoRow] = [InfoRow("Name", d.localizedName)]
        let f = d.activeFormat
        let dims = f.supportedMaxPhotoDimensions.max { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
        if let dims {
            let mp = Double(dims.width) * Double(dims.height) / 1_000_000
            rows.append(InfoRow("Max photo", "\(dims.width) × \(dims.height) (\(String(format: "%.0f", mp)) MP)"))
        }
        rows.append(InfoRow("Field of view", String(format: "%.0f°", f.videoFieldOfView)))
        rows.append(InfoRow("Aperture", String(format: "f/%.2f", d.lensAperture)))
        rows.append(InfoRow("ISO range", String(format: "%.0f to %.0f", f.minISO, f.maxISO)))
        rows.append(InfoRow("Zoom range", String(format: "%.1f× to %.0f×", d.minAvailableVideoZoomFactor, d.maxAvailableVideoZoomFactor)))
        rows.append(InfoRow("Autofocus", d.isFocusModeSupported(.continuousAutoFocus) ? "Yes" : "Fixed focus"))
        if d.minimumFocusDistance > 0 { rows.append(InfoRow("Closest focus", "\(d.minimumFocusDistance) mm")) }
        rows.append(InfoRow("Flash", d.hasFlash ? "Yes" : "No"))
        rows.append(InfoRow("Torch", d.hasTorch ? "Yes" : "No"))
        rows.append(InfoRow("Stabilization", f.isVideoStabilizationModeSupported(.cinematicExtended) ? "Cinematic" : (f.isVideoStabilizationModeSupported(.standard) ? "Standard" : "None")))
        rows.append(InfoRow("Max video frame rate", String(format: "%.0f fps", f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)))
        rows.append(InfoRow("HDR video", f.isVideoHDRSupported ? "Yes" : "No"))
        return rows
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onTap: (CGPoint) -> Void

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        v.onTap = onTap
        return v
    }
    func updateUIView(_ v: PreviewView, context: Context) { v.onTap = onTap }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onTap: ((CGPoint) -> Void)?
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func tapped(_ g: UITapGestureRecognizer) {
            onTap?(previewLayer.captureDevicePointConverted(fromLayerPoint: g.location(in: self)))
        }
    }
}
