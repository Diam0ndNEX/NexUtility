import SwiftUI
import NexCore
import NexUI

/// The network group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexNet/Tools/<ToolName>/.
public enum NexNetModule: ToolModule {
    public static let category = ToolCategory.network

    @MainActor public static var tools: [ToolDescriptor] {
        [
            PingTool.descriptor,
            TracerouteTool.descriptor,
            DNSLookupTool.descriptor,
            DNSBenchmarkTool.descriptor,
            WhoisTool.descriptor,
            PortScannerTool.descriptor,
            PortCheckTool.descriptor,
            LANScannerTool.descriptor,
            WakeOnLANTool.descriptor,
            SpeedTestTool.descriptor,
            DownloadTimeTool.descriptor,
            HealthCheckTool.descriptor,
            IPInfoTool.descriptor,
            IPv6TestTool.descriptor,
            WebsiteTestTool.descriptor,
            WiFiTransferTool.descriptor,
            DataUsageTool.descriptor,
        ]
    }
}
