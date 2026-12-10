import NexUI
import NexDocs
import NexArchive
import NexMedia
import NexNet
import NexDev
import NexEveryday
import NexDevice

/// Every feature package's module, in Tools order. Feature work never needs to edit this file:
/// add tools to the package's own <Package>Module.swift instead.
enum ToolModules {
    static let all: [any ToolModule.Type] = [
        NexDocsModule.self,
        NexArchiveModule.self,
        NexMediaModule.self,
        NexNetModule.self,
        NexDevModule.self,
        NexEverydayModule.self,
        NexDeviceModule.self,
    ]
}
