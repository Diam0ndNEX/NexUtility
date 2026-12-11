import SwiftUI
import UIKit
import NexCore
import NexUI

/// Device › System Info.
public enum SystemInfoTool {
    public static let id = "device.info"
    public static let info = ToolInfo(
        id: id, title: "System Info",
        subtitle: "Model, chip, cores, RAM, screen, GPU, iOS build, uptime and capabilities",
        symbol: "info.circle", category: .device,
        keywords: ["about", "device", "model", "identifier", "chip", "cpu", "gpu", "metal", "ram", "screen", "ppi",
                   "resolution", "refresh rate", "hdr", "ios version", "build", "kernel", "uptime", "specs", "hardware"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { SystemInfoView() } }
}

struct SystemInfoView: View {
    @State private var sections: [InfoSection] = []

    var body: some View {
        DevicePage {
            header
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)], spacing: 16) {
                ForEach(sections) { section in
                    DeviceCard(section.title, symbol: symbol(section.title)) {
                        ForEach(section.rows) { InfoLine($0.label, $0.value) }
                    }
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ShareLink(item: InfoText.render(sections)) { Label("Share", systemImage: "square.and.arrow.up") }
                CopyButton(InfoText.render(sections), title: "Copy All")
            }
        }
        .task {
            sections = SystemInfoCollector.collect()
            // Uptime ticks; refresh every 30 s while open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                sections = SystemInfoCollector.collect()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(systemName: UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(ToolCategory.device.tint)
                .frame(width: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(DeviceCatalog.displayName(for: DeviceCatalog.identifier)).font(.title2.weight(.bold))
                Text([DeviceCatalog.current?.chip, "\(MemoryStats.marketingGB(ProcessInfo.processInfo.physicalMemory)) GB RAM",
                      StorageStats.snapshot()?.marketingSize].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func symbol(_ title: String) -> String {
        switch title {
        case "Device": "iphone.gen3"
        case "Screen": "rectangle.on.rectangle"
        case "Graphics": "cpu"
        case "Software": "gearshape.2"
        default: "checklist"
        }
    }
}
