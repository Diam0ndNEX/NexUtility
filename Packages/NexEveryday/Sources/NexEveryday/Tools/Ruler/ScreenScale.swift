import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// How many screen points make one real millimetre on this device.
enum ScreenScale {
    /// Known panels: points per inch from pixels per inch / scale.
    static func estimatedPointsPerInch(idiom: Int, screenSize: CGSize, scale: CGFloat) -> CGFloat {
        let short = min(screenSize.width, screenSize.height)
        if idiom == 1 {                              // iPad
            return short < 760 ? 326 / 2 : 264 / 2   // iPad mini vs other iPads
        }
        // iPhone: 3x panels are 458–460 ppi (Pro, Pro Max, Plus ~ 460), 2x are 326 ppi.
        if scale >= 3 { return 460 / 3 }
        return 326 / 2
    }

    @MainActor static var defaultPointsPerMM: CGFloat {
        #if canImport(UIKit)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let size = scene?.screen.bounds.size ?? CGSize(width: 440, height: 956)
        let scale = scene?.screen.scale ?? 3
        let idiom = UIDevice.current.userInterfaceIdiom == .pad ? 1 : 0
        return estimatedPointsPerInch(idiom: idiom, screenSize: size, scale: scale) / 25.4
        #else
        return 132 / 25.4
        #endif
    }
}

