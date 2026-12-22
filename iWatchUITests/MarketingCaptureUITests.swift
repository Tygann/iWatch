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

    private enum MatrixTarget {
        case iPad, phone, duoFolded, duoUnfolded

        var orientation: UIDeviceOrientation {
            self == .iPad ? .landscapeLeft : .portrait
        }

        var nativeGeometry: (Int, Int) {
            switch self {
            case .iPad: return (2752, 2064)
            case .phone: return (1206, 2622)
            case .duoFolded: return (1398, 2034)
            case .duoUnfolded: return (2853, 2007)
            }
        }

        var requiresHinge: Bool {
            self == .duoFolded || self == .duoUnfolded
        }

        var requiresLandscapeScene: Bool {
            self == .iPad || self == .duoUnfolded
        }
    }

    @MainActor
    func testCaptureFullCloudProfile() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["IWATCH_CLOUD_MATRIX_CAPTURE"] == "1")
        continueAfterFailure = false
        XCTAssertEqual(environment["CI_XCODE_CLOUD"], "TRUE")
        XCTAssertEqual(environment["CI_TEST_DESTINATION_RUNTIME"], "iOS 27.3")
        let profile = try XCTUnwrap(environment["IWATCH_MATRIX_PROFILE"], "Select the exact private capture profile")
        let destination = try XCTUnwrap(environment["CI_TEST_DESTINATION_DEVICE_TYPE"])
        let target: MatrixTarget
        let models: [String]
        switch profile {
        case "iphone": target = .phone; models = ["iPhone 18 Pro"]
        case "duo-outer": target = .duoFolded; models = ["iPhone Duo"]
        case "duo-inner": target = .duoUnfolded; models = ["iPhone Duo"]
        case "ipad":
            target = .iPad
            models = ["iPad Pro 13-inch (M5)", "iPad Pro 13-inch (M5) (12GB)", "iPad Pro 13-inch (M5) (16GB)"]
        default: return XCTFail("Unknown iWatch capture profile")
        }
        XCTAssertTrue(models.contains(destination), "Apple did not nominate the exact capture device")
        let evidence = [
            "profile": profile, "destinationModel": destination,
            "destinationUUID": try XCTUnwrap(environment["CI_TEST_DESTINATION_UDID"]),
            "runtime": environment["CI_TEST_DESTINATION_RUNTIME"] ?? "",
            "commit": try XCTUnwrap(environment["CI_COMMIT"]),
            "buildNumber": try XCTUnwrap(environment["CI_BUILD_NUMBER"]),
        ]
        let metadata = XCTAttachment(data: try JSONEncoder().encode(evidence), uniformTypeIdentifier: "public.json")
        metadata.name = "iwatch-matrix-apple-destination"
        metadata.lifetime = .keepAlways
        add(metadata)
        try captureFullSet(target, theme: "dark", themeOption: "2")
        if target == .phone { try captureFullSet(target, theme: "light", themeOption: "1") }
    }

    @MainActor
    func testCaptureFullIPadSet() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IWATCH_FULL_IPAD_CAPTURE"] == "1")
        continueAfterFailure = false
        XCTAssertEqual(UIDevice.current.userInterfaceIdiom, .pad)
        try captureFullSet(.iPad, theme: "dark", themeOption: "2")
    }

    @MainActor
    func testCaptureFullPhoneSet() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IWATCH_FULL_PHONE_CAPTURE"] == "1")
        continueAfterFailure = false
        XCTAssertEqual(UIDevice.current.userInterfaceIdiom, .phone)
        try captureFullSet(.phone, theme: "dark", themeOption: "2")
        try captureFullSet(.phone, theme: "light", themeOption: "1")
    }

    @MainActor
    func testCaptureFullDuoFoldedSet() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IWATCH_FULL_DUO_FOLDED_CAPTURE"] == "1")
        continueAfterFailure = false
        XCTAssertEqual(UIDevice.current.userInterfaceIdiom, .phone)
        try captureFullSet(.duoFolded, theme: "dark", themeOption: "2")
    }

    @MainActor
    func testCaptureFullDuoUnfoldedSet() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IWATCH_FULL_DUO_UNFOLDED_CAPTURE"] == "1")
        continueAfterFailure = false
        try captureFullSet(.duoUnfolded, theme: "dark", themeOption: "2")
    }

    @MainActor
    private func setOrCheckPose(_ target: MatrixTarget, set: Bool) throws {
        if target.requiresHinge {
#if compiler(>=6.4.4)
            let hinge = try XCTUnwrap(XCUIDevice.shared.hinge, "Expected the exact iPhone Duo simulator")
            let expectedAngle: CGFloat = target == .duoUnfolded ? .pi : 0
            if set && abs(hinge.angle - expectedAngle) > 0.08 {
                hinge.angle = expectedAngle
                let deadline = Date().addingTimeInterval(10)
                while abs(hinge.angle - expectedAngle) > 0.08 && Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                }
            }
            XCTAssertEqual(hinge.angle, expectedAngle, accuracy: 0.08)
            print("Marketing native Duo hinge verified: \(hinge.angle)")
#else
            XCTFail("Use exact Xcode 27.3 or compatible SDK for Duo hinge verification")
            return
#endif
        }
        if set { XCUIDevice.shared.orientation = target.orientation }
        XCTAssertEqual(XCUIDevice.shared.orientation, target.orientation)
    }

    @MainActor
    private func captureFullSet(_ target: MatrixTarget, theme: String, themeOption: String) throws {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_MARKETING_CAPTURE", "UITEST_MARKETING_FULL_MATRIX",
                                "UITEST_START_ON_SHOWS", "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US",
                                "-appTheme", themeOption]
        if !target.requiresHinge { XCUIDevice.shared.orientation = target.orientation }
        app.launch()
        defer { app.terminate() }
        try setOrCheckPose(target, set: true)
        let darkMatter = app.buttons["Dark Matter, Season 2 Episode 7, Continue Watching"]
        XCTAssertTrue(darkMatter.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Continue Watching"].exists)
        XCTAssertFalse(app.buttons["UI Test Movie"].exists)
        let comingUp = app.buttons["Coming Up"].firstMatch
        XCTAssertTrue(comingUp.waitForExistence(timeout: 20), "Coming Up must load")
        let schedulePick = app.buttons["Eshref Tek"].firstMatch
        XCTAssertTrue(schedulePick.waitForExistence(timeout: 10), "Coming Up must contain verified schedule pick Eshref Tek")
        XCTAssertGreaterThan(schedulePick.frame.minY, comingUp.frame.minY)
        try captureMatrixScene("shows", target: target, theme: theme)
        app.terminate()
        app.launchArguments.append("UITEST_MARKETING_SEVERANCE")
        app.launch()
        try captureSeverance(app, target: target, theme: theme)
        app.terminate()
        app.launchArguments.removeAll { $0 == "UITEST_MARKETING_SEVERANCE" }
        app.launch()
        let movieTab = app.tabBars.buttons["Movies"].firstMatch
        let movies = movieTab.exists ? movieTab : app.buttons["Movies"].firstMatch
        XCTAssertTrue(movies.waitForExistence(timeout: 12))
        movies.tap()
        XCTAssertTrue(app.staticTexts["To Watch"].waitForExistence(timeout: 12))
        let movie = app.buttons["Blade Runner 2049"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["The Substance"].exists)
        XCTAssertTrue(app.buttons["Avengers: Doomsday"].exists, "Current trending pick must appear in the staged watchlist")
        try captureMatrixScene("movie-watchlist", target: target, theme: theme)
        movie.tap()
        XCTAssertTrue(app.buttons["Viewing status: Watchlist"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Blade Runner 2049"].exists)
        try captureMatrixScene("movie-details", target: target, theme: theme)

        app.terminate()
        app.launch()
        let search = app.tabBars.buttons["Search"].firstMatch
        let searchButton = search.exists ? search : app.buttons["Search"].firstMatch
        XCTAssertTrue(searchButton.waitForExistence(timeout: 10))
        searchButton.tap()
        XCTAssertTrue(app.buttons["Trending"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Browse"].exists)
        let trend = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Avengers: Doomsday")).firstMatch
        XCTAssertTrue(trend.waitForExistence(timeout: 8), "Frozen Search must show the current movie trend")
        try captureMatrixScene("search", target: target, theme: theme)
    }

    @MainActor
    private func captureSeverance(_ app: XCUIApplication, target: MatrixTarget, theme: String) throws {
        let severance = app.buttons["Severance, Season 2 Episode 3, Continue Watching"]
        XCTAssertTrue(severance.waitForExistence(timeout: 20), "Staged Season 2 must resume at Episode 3")
        severance.tap()
        let showPane = app.scrollViews["episode-show-pane"].firstMatch
        let menu = app.buttons["episode-detail-menu"].firstMatch
        let deadline = Date().addingTimeInterval(15)
        while !showPane.exists && !menu.exists && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        let scrollTarget: XCUIElement
        if showPane.exists {
            scrollTarget = showPane
        } else {
            XCTAssertTrue(menu.exists)
            menu.tap()
            let goToShow = app.buttons["Go to Show"].firstMatch
            XCTAssertTrue(goToShow.waitForExistence(timeout: 10))
            goToShow.tap()
            scrollTarget = app
        }
        let seasons = app.staticTexts["Seasons"].firstMatch
        let seasonOne = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Season 1")).firstMatch
        let seasonTwo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Season 2")).firstMatch
        let firstEpisode = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Hello, Ms. Cobel")).firstMatch
        let nextEpisode = app.staticTexts["E3 • Who Is Alive?"].firstMatch
        for _ in 0..<7 {
            if seasons.exists && seasonOne.isHittable && seasonTwo.isHittable && firstEpisode.isHittable { break }
            scrollTarget.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(seasons.exists, "The ordinary in-page poster selector should be displayed")
        XCTAssertTrue(seasonOne.isHittable && seasonTwo.isHittable, "Both authentic season options must be visible")
        if !firstEpisode.isHittable { seasonTwo.tap() }
        XCTAssertTrue(firstEpisode.waitForExistence(timeout: 8), "Show the real Season 2 list")
        XCTAssertTrue(nextEpisode.waitForExistence(timeout: 8), "Show the next unwatched episode")
        if target.requiresLandscapeScene {
            XCTAssertTrue(showPane.exists, "Landscape episode scene must expose the authentic split pane")
            let cast = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Adam Scott")).firstMatch
            XCTAssertTrue(cast.waitForExistence(timeout: 8), "The landscape episode pane must show the real, frozen cast")
            XCTAssertTrue(firstEpisode.isHittable && nextEpisode.isHittable, "Show watched and unwatched progress together")
        }
        if target == .duoFolded {
            for _ in 0..<3 where !nextEpisode.isHittable || nextEpisode.frame.maxY > app.frame.maxY - 40 {
                let start = scrollTarget.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.73))
                let end = scrollTarget.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.59))
                start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.09)
            }
            XCTAssertTrue(seasonOne.isHittable && seasonTwo.isHittable, "Keep both seasons visible")
            XCTAssertTrue(firstEpisode.isHittable && nextEpisode.isHittable && nextEpisode.frame.maxY < app.frame.maxY - 24,
                          "Folded capture must visibly include watched and unwatched rows")
        }
        try captureMatrixScene("episode-progress", target: target, theme: theme)
    }

    @MainActor
    private func captureMatrixScene(_ scene: String, target: MatrixTarget, theme: String) throws {
        try setOrCheckPose(target, set: false)
        let attachmentName = "iwatch-marketing-\(theme)-\(scene)"
        let bytes: Data
        switch target {
        case .iPad:
            try captureExactLandscape(attachmentName, requestCount: 5)
            return
        case .duoUnfolded:
            bytes = try nativeFramebuffer("iwatch-apple-duo-unfolded.request")
        case .phone, .duoFolded:
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            bytes = XCUIScreen.main.screenshot().pngRepresentation
        }
        try addNativeCapture(bytes, attachmentName: attachmentName, expected: target.nativeGeometry)
    }

    @MainActor
    private func captureExactLandscape(_ assetName: String, requestCount: Int = 1) throws {
        XCTAssertEqual(UIDevice.current.userInterfaceIdiom, .pad, "The probe is iPad only")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertEqual(XCUIDevice.shared.orientation, .landscapeLeft)
        if assetName == "iwatch-marketing-synthetic-ipad-landscape" {
            XCTAssertTrue(XCUIApplication().staticTexts["Low Tide"].isHittable, "Only the expected fictional scene may be captured")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2.0))
        let requestName = requestCount == 5 ? "iwatch-apple-ipad-matrix.request" : "iwatch-apple-landscape-probe.request"
        try addNativeCapture(nativeFramebuffer(requestName), attachmentName: assetName, expected: (2752, 2064))
    }

    @MainActor
    private func nativeFramebuffer(_ requestName: String) throws -> Data {
        let home = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("tmp")
        let request = home.appendingPathComponent(requestName)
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
        return try Data(contentsOf: image)
    }

    @MainActor
    private func addNativeCapture(_ png: Data, attachmentName: String, expected: (Int, Int)) throws {
        let header = Array(png.prefix(24))
        guard header.count == 24 else { return XCTFail("Missing native PNG header") }
        XCTAssertEqual(Array(header[0..<16]), [137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82])
        func dimension(at i: Int) -> Int { header[i..<(i + 4)].reduce(0) { ($0 << 8) | Int($1) } }
        XCTAssertEqual(dimension(at: 16), expected.0)
        XCTAssertEqual(dimension(at: 20), expected.1)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = attachmentName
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
