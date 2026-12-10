import XCTest

/// Walks every screen on the current simulator and saves a PNG per screen to $NEXUTILITY_SHOTS
/// (CI passes TEST_RUNNER_NEXUTILITY_SHOTS). Claude reviews these before each release.
/// Screens are opened with launch arguments (see AppRouter.init), so the tour doesn't depend on tab-bar layout.
final class UITour: XCTestCase {
    private var shotsDir: URL? {
        ProcessInfo.processInfo.environment["NEXUTILITY_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    override func setUp() { continueAfterFailure = true }

    private func launch(_ args: [String], appearance: String = "dark") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-NexDemoData", "YES", "-appearance", appearance] + args
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        sleep(1)
        return app
    }

    private func shot(_ name: String, _ app: XCUIApplication) {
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
        var app = launch(["-NexStartTab", "home"])
        shot("01-home", app)
        app.swipeUp()
        shot("02-home-scrolled", app)

        app = launch(["-NexStartTab", "tools"])
        shot("03-tools", app)

        app = launch(["-NexStartTool", "documents.hash"])
        shot("04-hash-tool", app)
        let textSegment = app.buttons["Text"].firstMatch
        if textSegment.waitForExistence(timeout: 5) {
            textSegment.tap()
            let field = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields["Text to hash"].firstMatch
            if field.waitForExistence(timeout: 5) {
                field.tap()
                field.typeText("abc")
                sleep(1)
                shot("05-hash-text-result", app)
            }
        }

        app = launch(["-NexStartCategory", "network"])
        shot("06-empty-category", app)

        app = launch(["-NexStartTab", "files"])
        shot("07-files", app)

        app = launch(["-NexStartTab", "history"])
        shot("08-history", app)

        app = launch(["-NexStartTab", "search", "-NexSearchQuery", "sha"])
        shot("09-search", app)

        app = launch(["-NexStartTab", "settings"])
        shot("10-settings", app)

        app = launch(["-NexStartSetting", "appearance"])
        shot("11-appearance", app)

        app = launch(["-NexStartSetting", "capabilities"])
        shot("12-capabilities", app)

        app = launch(["-NexStartSetting", "about"])
        shot("13-about", app)

        app = launch(["-NexStartInbox", "YES"])
        shot("14-inbox", app)

        app = launch(["-NexStartTab", "home"], appearance: "light")
        shot("15-home-light", app)
        app = launch(["-NexStartTool", "documents.hash"], appearance: "light")
        shot("16-hash-light", app)
    }
}
