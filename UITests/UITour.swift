import XCTest

/// Walks every screen and saves a PNG per screen to $NEXUTILITY_SHOTS (CI passes TEST_RUNNER_NEXUTILITY_SHOTS;
/// tools/ci/test.sh also prints them into the log). The app's tour mode (-NexTour YES, AppRouter.tourSteps)
/// moves to the next screen each time the hidden "Tour Next" button is tapped and names the screen in the
/// hidden "nex-tour-step" label. Every registered tool is visited automatically: nobody edits this file
/// to get a screenshot of a new tool.
final class UITour: XCTestCase {
    private var shotsDir: URL? {
        ProcessInfo.processInfo.environment["NEXUTILITY_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }
    private var counter = 0

    override func setUp() { continueAfterFailure = true }

    private func launch(appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-NexDemoData", "YES", "-NexTour", "YES", "-appearance", appearance]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        _ = app.buttons["nex-tour-next"].waitForExistence(timeout: 15)
        return app
    }

    /// Advances the tour; returns the new screen's name ("end" when done).
    @discardableResult
    private func next(_ app: XCUIApplication) -> String {
        let button = app.buttons["nex-tour-next"].firstMatch
        guard button.waitForExistence(timeout: 5) else { return "end" }
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        usleep(900_000)
        let label = app.staticTexts["nex-tour-step"].firstMatch
        return label.exists ? label.label : "unknown-\(counter)"
    }

    private func shot(_ name: String) {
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
        var step = next(app)
        var guardCount = 0
        while step != "end" && guardCount < 400 {
            guardCount += 1
            shot(step)
            if step == "tab-home" {
                app.swipeUp()
                shot("tab-home-scrolled")
                app.swipeDown()
            }
            if step == "tool-documents.hash" { typeHashText(app) }
            step = next(app)
        }

        let light = launch(appearance: "light")
        shot("light-" + next(light))   // home
        next(light)                     // tools
        shot("light-" + next(light))   // hash tool
    }

    private func typeHashText(_ app: XCUIApplication) {
        let textSegment = app.buttons["Text"].firstMatch
        guard textSegment.waitForExistence(timeout: 3) else { return }
        textSegment.tap()
        let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        guard field.waitForExistence(timeout: 3) else { return }
        field.tap()
        field.typeText("abc")
        app.navigationBars.firstMatch.tap()
        usleep(600_000)
        shot("tool-documents.hash-text-result")
    }
}
