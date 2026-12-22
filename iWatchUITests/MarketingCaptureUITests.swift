import UIKit
import XCTest

final class MarketingCaptureUITests: XCTestCase {
    @MainActor
    func testCaptureThreeScreens() throws {
        // Never take or retain marketing screenshots in the ordinary test suite.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IWATCH_MARKETING_CAPTURE"] == "1")
        continueAfterFailure = false

        let landscapeProbe = ProcessInfo.processInfo.environment["IWATCH_LANDSCAPE_PROBE"] == "1"
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_MARKETING_CAPTURE", "UITEST_START_ON_SHOWS",
                                "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US", "-appTheme", landscapeProbe ? "2" : "dark"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Continue Watching"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Low Tide"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["UI Test Movie"].exists)
        if landscapeProbe {
            try captureExactLandscape("iwatch-marketing-synthetic-ipad-landscape")
            return
        }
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
    func testCapturePublicMovieScene() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IWATCH_PUBLIC_MOVIE_CAPTURE"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_MARKETING_CAPTURE", "UITEST_MARKETING_PUBLIC_MOVIE",
                                "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US", "-appTheme", "2"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        defer { app.terminate() }
        let movie = app.buttons["Blade Runner 2049"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Distant Signal"].exists, "The real-title fixture must not fall back to fictional content")
        movie.tap()
        XCTAssertTrue(app.buttons["Viewing status: Watchlist"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Blade Runner 2049"].firstMatch.exists)
        try captureExactLandscape("iwatch-marketing-dark-movie-details-public")
    }

    @MainActor
    private func captureExactLandscape(_ assetName: String) throws {
        XCTAssertEqual(UIDevice.current.userInterfaceIdiom, .pad, "The probe is iPad only")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertEqual(XCUIDevice.shared.orientation, .landscapeLeft)
        if assetName == "iwatch-marketing-synthetic-ipad-landscape" {
            XCTAssertTrue(XCUIApplication().staticTexts["Low Tide"].isHittable, "Only the expected fictional scene may be captured")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2.0))
        let home = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("tmp")
        let request = home.appendingPathComponent("iwatch-apple-landscape-probe.request")
        let nonce = UUID().uuidString
        let image = home.appendingPathComponent("iwatch-landscape-\(nonce).png")
        defer {
            try? FileManager.default.removeItem(at: request)
            try? FileManager.default.removeItem(at: image)
        }
        try Data(nonce.utf8).write(to: request, options: .atomic)
        let deadline = Date().addingTimeInterval(20)
        while !FileManager.default.fileExists(atPath: image.path), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let png = try Data(contentsOf: image)
        let header = Array(png.prefix(24))
        guard header.count == 24 else { return XCTFail("Missing native PNG header") }
        XCTAssertEqual(Array(header[0..<16]), [137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82])
        func dimension(at i: Int) -> Int { header[i..<(i + 4)].reduce(0) { ($0 << 8) | Int($1) } }
        XCTAssertEqual(dimension(at: 16), 2752)
        XCTAssertEqual(dimension(at: 20), 2064)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = assetName
        attachment.lifetime = .keepAlways
        add(attachment)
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
