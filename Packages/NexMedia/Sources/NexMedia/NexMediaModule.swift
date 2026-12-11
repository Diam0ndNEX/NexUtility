import SwiftUI
import NexCore
import NexUI

/// The media group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexMedia/Tools/<ToolName>/.
public enum NexMediaModule: ToolModule {
    public static let category = ToolCategory.media

    @MainActor public static var tools: [ToolDescriptor] {
        [
            // Video and audio
            VideoCompressTool.descriptor,
            VideoConvertTool.descriptor,
            VideoTrimTool.descriptor,
            VideoMergeTool.descriptor,
            VideoFramesTool.descriptor,
            ExtractAudioTool.descriptor,
            AudioConvertTool.descriptor,
            AudioTagsTool.descriptor,
            // Image lab and privacy
            ImageConvertTool.descriptor,
            ImageResizeTool.descriptor,
            ImageStitchTool.descriptor,
            WatermarkTool.descriptor,
            ColorExtractTool.descriptor,
            MetadataTool.descriptor,
            RedactTool.descriptor,
            IDPhotoTool.descriptor,
            GIFMakerTool.descriptor,
            HDRConvertTool.descriptor,
            EnhanceTool.descriptor,
            PhotoCleanerTool.descriptor,
        ]
    }
}
