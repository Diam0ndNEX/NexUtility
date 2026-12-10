import XCTest

/// Screenshots every screen into $NEXUTILITY_SHOTS (CI passes TEST_RUNNER_NEXUTILITY_SHOTS; tools/ci/test.sh
/// also prints them into the log). With -NexTour YES the app moves through AppRouter.tourSteps by itself
/// (fixed screens, then every registered tool) and names the current screen in the hidden "nex-tour-step"
/// label; this test only waits for the name to change and takes the picture. Nobody edits this file to get a
/// screenshot of a new tool. Tools show sample content when DemoMode.isActive (-NexDemoData YES).
final class UITour: XCTestCase {
    private var shotsDir: URL? {
        ProcessInfo.processInfo.environment["NEXUTILITY_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }
    private var counter = 0

    override func setUp() {
        continueAfterFailure = true
        executionTimeAllowance = 900
    }

    private func launch(appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-NexDemoData", "YES", "-NexTour", "YES", "-appearance", appearance]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        return app
    }

    /// Waits until the tour shows a screen other than `previous`; returns its name ("end" when done or stuck).
    private func waitForStep(after previous: String, in app: XCUIApplication) -> String {
        let label = app.staticTexts["nex-tour-step"].firstMatch
        let deadline = Date().addingTimeInterval(12)
        while Date() < deadline {
            if label.exists, label.label != previous, label.label != "start" { return label.label }
            usleep(200_000)
        }
        return "end"
    }

    private func shot(_ name: String) {
        usleep(500_000) // let the screen settle
        counter += 1
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = shotsDir else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? png.write(to: dir.appendingPathComponent(String(format: "%@-%03d-%@.png", device, counter, name)))
    }

    func testTour() throws {
        let app = launch(appearance: "dark")
        var step = waitForStep(after: "start", in: app)
        var steps = 0
        while step != "end" && steps < 300 {
            steps += 1
            shot(step)
            step = waitForStep(after: step, in: app)
        }
        XCTAssertGreaterThan(steps, 5, "the tour did not advance")
        app.terminate()

        let light = launch(appearance: "light")
        var lightStep = waitForStep(after: "start", in: light)
        var taken = 0
        while lightStep != "end" && taken < 2 {
            if lightStep == "tab-home" || lightStep == "tool-documents.hash" { shot("light-" + lightStep); taken += 1 }
            lightStep = waitForStep(after: lightStep, in: light)
        }
        light.terminate()
    }
}
