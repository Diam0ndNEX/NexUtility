import SwiftUI
import NexCore
import NexUI

/// The device group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexDevice/Tools/<ToolName>/.
public enum NexDeviceModule: ToolModule {
    public static let category = ToolCategory.device

    @MainActor public static var tools: [ToolDescriptor] {
        // The battery log records level changes whenever the app runs (see Battery Monitor).
        BatteryLogger.shared.install()
        var list: [ToolDescriptor] = [
            MonitorTool.descriptor,
            SystemInfoTool.descriptor,
            DisplayTestTool.descriptor,
            TouchTestTool.descriptor,
            SensorsTool.descriptor,
            GPSTool.descriptor,
            FaceIDTestTool.descriptor,
            CameraTestTool.descriptor,
            LiDARTestTool.descriptor,
            ButtonTestTool.descriptor,
            SpeakerMicTestTool.descriptor,
            ToneGeneratorTool.descriptor,
            HapticsTestTool.descriptor,
            AudioRouteTool.descriptor,
            HeadTrackingTool.descriptor,
            BluetoothScannerTool.descriptor,
            ControllerTestTool.descriptor,
            SoundMeterTool.descriptor,
            StorageSpeedTool.descriptor,
            StressTestTool.descriptor,
            ClipboardTool.descriptor,
            FontsTool.descriptor,
            LocaleTool.descriptor,
            BatteryTool.descriptor,
            AnalyticsLogTool.descriptor,
            WebFingerprintTool.descriptor,
            CheckupTool.descriptor,
            FloatingMonitorTool.descriptor,
        ]
        // NFC Reader only appears on devices that have a reader (not on iPad).
        if HardwareTests.nfcSupported {
            list.insert(NFCReaderTool.descriptor, at: list.firstIndex { $0.id == "device.controllers" } ?? list.endIndex)
        }
        return list
    }
}
