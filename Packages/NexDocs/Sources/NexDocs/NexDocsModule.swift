import SwiftUI
import NexCore
import NexUI

/// The Documents group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexDocs/Tools/<ToolName>/.
public enum NexDocsModule: ToolModule {
    public static let category = ToolCategory.documents

    @MainActor public static var tools: [ToolDescriptor] {
        [
            HashTool.descriptor,
        ]
    }
}
