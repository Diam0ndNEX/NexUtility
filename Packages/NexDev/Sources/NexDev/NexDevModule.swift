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
            JSONTool.descriptor,
            RegexTool.descriptor,
            DiffTool.descriptor,
            TimestampTool.descriptor,
            IdentifierTool.descriptor,
            JWTTool.descriptor,
            BaseConverterTool.descriptor,
            UnicodeTool.descriptor,
            URLParserTool.descriptor,
            CronTool.descriptor,
            ChmodTool.descriptor,
            RedactTool.descriptor,
            LinkCleanerTool.descriptor,
            NumberSequenceTool.descriptor,
            TranscribeTool.descriptor,
            ColorTool.descriptor, QRTool.descriptor, EncryptTool.descriptor, PasswordTool.descriptor,
        ]
    }
}
