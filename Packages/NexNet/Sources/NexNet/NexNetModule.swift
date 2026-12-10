import SwiftUI
import NexCore
import NexUI

/// The network group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexNet/Tools/<ToolName>/.
public enum NexNetModule: ToolModule {
    public static let category = ToolCategory.network

    @MainActor public static var tools: [ToolDescriptor] {
        [
            // Add tools here, e.g. ExampleTool.descriptor,
        ]
    }
}
