import SwiftUI
import NexCore
import NexUI

/// The everyday group. Every tool of this group is listed here, one line each.
/// See docs/CONTRIBUTING.md: put each tool in its own folder under Sources/NexEveryday/Tools/<ToolName>/.
public enum NexEverydayModule: ToolModule {
    public static let category = ToolCategory.everyday

    @MainActor public static var tools: [ToolDescriptor] {
        [
            LoanTool.descriptor,
            DateCalcTool.descriptor,
            RulerTool.descriptor,
        ] + CalculatorTools.descriptors
    }
}
