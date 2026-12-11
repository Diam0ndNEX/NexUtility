import SwiftUI
import UIKit

/// Drives the CI UI tour (launch arguments -NexTour YES -NexShotsDir <dir>, see tools/ci/test.sh).
/// The app shows every step of AppRouter.tourSteps, renders its own windows into
/// `<dir>/<device>-<NNN>-<prefix><step>.png` and finally writes `<device>-<prefix>done` and exits.
/// -NexTourOnly a,b limits the pictures to those steps; -NexShotPrefix names a pass (e.g. "light-").
@MainActor
enum TourCamera {
    private static let defaults = UserDefaults.standard
    private static var directory: URL? {
        defaults.string(forKey: "NexShotsDir").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    private static var only: Set<String>? {
        defaults.string(forKey: "NexTourOnly").map { Set($0.split(separator: ",").map(String.init)) }
    }
    private static var prefix: String { defaults.string(forKey: "NexShotPrefix") ?? "" }
    private static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }
    private static var counter = 0

    static func run(_ router: AppRouter) async {
        try? await Task.sleep(for: .seconds(2.5))
        let filter = Self.only
        let settle: Duration = directory == nil ? .seconds(4.5) : .seconds(1.6)
        while true {
            if router.showingInbox { // let the sheet finish closing before the next screen
                router.showingInbox = false
                try? await Task.sleep(for: .seconds(1.2))
            }
            router.advanceTour()
            let step = router.tourStepName
            if step == "end" { break }
            if let filter, !filter.contains(step) { continue }
            try? await Task.sleep(for: settle)
            capture(step)
        }
        finish()
    }

    private static func capture(_ name: String) {
        guard let directory = Self.directory else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let windows = scene.windows.filter { !$0.isHidden && $0.alpha > 0.01 }
        let bounds = scene.coordinateSpace.bounds
        guard bounds.width > 0, !windows.isEmpty else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            for window in windows { window.drawHierarchy(in: window.frame, afterScreenUpdates: false) }
        }
        counter += 1
        let file = String(format: "%@-%03d-%@%@.png", device, counter, prefix, name)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: directory.appendingPathComponent(file))
    }

    private static func finish() {
        guard let directory = Self.directory else { return }
        try? Data("\(counter)\n".utf8).write(to: directory.appendingPathComponent("\(device)-\(prefix)done"))
        exit(0)
    }
}
