import SwiftUI
import NexCore
import NexUI

/// The device group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexDevice/Tools/<ToolName>/.
public enum NexDeviceModule: ToolModule {
    public static let category = ToolCategory.device

    @MainActor public static var tools: [ToolDescriptor] {
        [
            // Add tools here, e.g. ExampleTool.descriptor,
        ]
    }
}
