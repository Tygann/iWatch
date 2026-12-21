import XCTest

final class MarketingCaptureUITests: XCTestCase {
    @MainActor
    func testCaptureThreeScreens() throws {
        // Never take or retain marketing screenshots in the ordinary test suite.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IWATCH_MARKETING_CAPTURE"] == "1")
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_MARKETING_CAPTURE", "UITEST_START_ON_SHOWS",
                                "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US", "-appTheme", "dark"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Continue Watching"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Low Tide"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["UI Test Movie"].exists)
        try capture("dashboard")

        let moviesTab = app.tabBars.buttons["Movies"].firstMatch
        XCTAssertTrue(moviesTab.waitForExistence(timeout: 10))
        moviesTab.tap()
        let movie = app.buttons["Distant Signal"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["To Watch"].exists)
        XCTAssertTrue(app.buttons["Night Orchard"].exists)
        try capture("watchlist")

        movie.tap()
        let marker = app.buttons["Viewing status: Watchlist"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Distant Signal"].exists)
        try capture("movie-detail")
    }

    @MainActor
    private func capture(_ name: String) throws {
        let screenshot = XCUIScreen.main.screenshot()
        let image = try XCTUnwrap(screenshot.image.cgImage)
        XCTAssertEqual(image.width, 1206, "Use a portrait 6.3-inch iPhone simulator (e.g. iPhone 17).")
        XCTAssertEqual(image.height, 2622)
        let attachment = XCTAttachment(data: screenshot.pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "iwatch-marketing-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
