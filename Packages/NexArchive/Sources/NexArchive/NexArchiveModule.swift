import SwiftUI
import NexCore
import NexUI

/// The archives group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexArchive/Tools/<ToolName>/.
public enum NexArchiveModule: ToolModule {
    public static let category = ToolCategory.archives

    @MainActor public static var tools: [ToolDescriptor] {
        InboxAutoExtract.start()
        return [
            ExtractTool.descriptor,
            CreateTool.descriptor,
            ViewerTool.descriptor,
            TestTool.descriptor,
            ConvertTool.descriptor,
            SplitJoinTool.descriptor,
            RepairTool.descriptor,
            BatchRenameTool.descriptor,
            DuplicatesTool.descriptor,
            LargeFilesTool.descriptor,
            StorageTool.descriptor,
        ]
    }
}
