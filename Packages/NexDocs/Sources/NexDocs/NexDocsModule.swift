import SwiftUI
import NexCore
import NexUI

/// The Documents group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexDocs/Tools/<ToolName>/.
public enum NexDocsModule: ToolModule {
    public static let category = ToolCategory.documents

    @MainActor public static var tools: [ToolDescriptor] {
        [
            WorkbenchTool.descriptor,
            MergeTool.descriptor,
            SplitTool.descriptor,
            ExtractTool.descriptor,
            RotateTool.descriptor,
            CompressTool.descriptor,
            OCRTool.descriptor,
            ImagesToPDFTool.descriptor,
            InfoTool.descriptor,
            PasswordTool.descriptor,
            StampTool.descriptor,
            NUpTool.descriptor,
            CropTool.descriptor,
            FlattenTool.descriptor,
<<<<<<< HEAD
            // Batch Rename lives in Archives & Files (archives.batch-rename); BatchRenameTool stays for its engine tests until merged there.
=======
            // Batch Rename lives in Archives & Files (archives.batch-rename).
>>>>>>> origin/main
            HashTool.descriptor,
        ]
    }
}
