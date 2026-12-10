import XCTest

/// Walks every screen and saves a PNG per screen to $NEXUTILITY_SHOTS (CI passes TEST_RUNNER_NEXUTILITY_SHOTS;
/// tools/ci/test.sh also prints them into the log). One launch per appearance: the app's tour mode
/// (-NexTour YES, AppRouter.tourSteps) moves to the next screen each time the hidden "Tour Next" button is tapped.
final class UITour: XCTestCase {
    private var shotsDir: URL? {
        ProcessInfo.processInfo.environment["NEXUTILITY_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    override func setUp() { continueAfterFailure = true }

    private func launch(appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-NexDemoData", "YES", "-NexTour", "YES", "-appearance", appearance]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        _ = app.buttons["nex-tour-next"].waitForExistence(timeout: 15)
        return app
    }

    private func next(_ app: XCUIApplication) {
        let button = app.buttons["nex-tour-next"].firstMatch
        if button.waitForExistence(timeout: 5) {
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        usleep(900_000)
    }

    private func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = shotsDir else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? png.write(to: dir.appendingPathComponent("\(device)-\(name).png"))
    }

    func testTour() throws {
        let app = launch(appearance: "dark")
        next(app); shot("01-home")
        app.swipeUp(); shot("02-home-scrolled")
        next(app); shot("03-tools")
        next(app); shot("04-hash-tool")
        let textSegment = app.buttons["Text"].firstMatch
        if textSegment.waitForExistence(timeout: 3) {
            textSegment.tap()
            let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
            if field.waitForExistence(timeout: 3) {
                field.tap()
                field.typeText("abc")
                app.navigationBars.firstMatch.tap() // dismiss the keyboard
                usleep(600_000)
                shot("05-hash-text-result")
            }
        }
        next(app); shot("06-empty-category")
        next(app); shot("07-files")
        next(app); shot("08-history")
        next(app); shot("09-search")
        next(app); shot("10-settings")
        next(app); shot("11-appearance")
        next(app); shot("12-capabilities")
        next(app); shot("13-about")
        next(app); shot("14-inbox")

        let light = launch(appearance: "light")
        next(light); shot("15-home-light")
        next(light); next(light); shot("16-hash-light")
    }
}
