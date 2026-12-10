import SwiftUI
import NexCore
import NexUI

/// The developer group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexDev/Tools/<ToolName>/.
public enum NexDevModule: ToolModule {
    public static let category = ToolCategory.developer

    @MainActor public static var tools: [ToolDescriptor] {
        [
            TextToolkitTool.descriptor,
            TextStatsTool.descriptor,
            EncoderTool.descriptor,
        ]
    }
}
