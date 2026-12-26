//
//  iWatchUITests.swift
//  iWatchUITests
//
//  Created by Tyler Keegan on 8/15/25.
//

import XCTest
import UIKit

final class iWatchUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testQuickWatchStandard() throws { verifyQuickWatch(accessibility: false) }

    @MainActor
    func testQuickWatchAccessibility() throws { verifyQuickWatch(accessibility: true) }

    @MainActor
    private func verifyQuickWatch(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_QUICK_WATCH"]
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        app.launch()
        let markSecond = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "episode-preview-watch-")).firstMatch
        XCTAssertTrue(markSecond.waitForExistence(timeout: 10))
        capture(app, "Quick watch cards - \(accessibility)")
        XCTAssertEqual(markSecond.label, "Mark UI Test Show, Season 1 Episode 2 watched")
        XCTAssertTrue(app.staticTexts["Second Look"].exists)
        markSecond.tap()
        let markThird = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier BEGINSWITH %@",
            "Mark UI Test Show, Season 1 Episode 3 watched", "episode-preview-watch-")).firstMatch
        XCTAssertTrue(markThird.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Mark Watched"].exists)
        capture(app, "Quick watch confirmation - \(accessibility)")
        app.buttons["Undo marking episode watched"].tap()
        XCTAssertTrue(markSecond.waitForExistence(timeout: 5))

        // Detail navigation stays on the marked episode until explicitly advanced.
        app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"].tap()
        let mark = app.buttons["Mark Watched"]
        XCTAssertTrue(mark.waitForExistence(timeout: 5))
        let next = app.buttons["Next Episode"]
        for _ in 0..<5 {
            if next.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(next.isEnabled)
        XCTAssertGreaterThanOrEqual(next.frame.height, 44)
        XCTAssertEqual(next.value as? String, "S1 E3 Third Time")
        XCTAssertTrue(app.buttons["Previous Episode"].isEnabled)
        mark.tap()
        XCTAssertTrue(app.buttons["Watched"].waitForExistence(timeout: 5))
        capture(app, "Explicit next episode - \(accessibility)")
        next.tap()
        XCTAssertTrue(app.staticTexts["S1 E3 • Third Time"].waitForExistence(timeout: 5))
        XCTAssertTrue(mark.waitForExistence(timeout: 5))
        mark.tap()
        XCTAssertTrue(app.buttons["Watched"].waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled)
        app.buttons["Previous Episode"].tap()
        XCTAssertTrue(app.staticTexts["S1 E2 • Second Look"].waitForExistence(timeout: 5))
        if #available(iOS 27.0, *) {
            let close = app.buttons["episode-detail-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
        } else {
            let navigationBack = app.navigationBars.buttons["Shows"]
            if navigationBack.exists {
                navigationBack.tap()
            } else {
                let railBack = app.buttons["BackButton"]
                XCTAssertTrue(railBack.waitForExistence(timeout: 5))
                railBack.tap()
            }
        }
        // Continue Watching can be empty after both remaining episodes are watched.
        XCTAssertTrue(app.staticTexts["S1 E2 • Second Look"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(markThird.exists)
        capture(app, "Return from episode details - \(accessibility)")
        app.terminate()
    }

    @MainActor
    private func setSettingsSwitch(_ toggle: XCUIElement, on: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let target = on ? "1" : "0"
        XCTAssertTrue(toggle.isHittable && toggle.isEnabled, file: file, line: line)
        guard toggle.isHittable && toggle.isEnabled else { return }
        if toggle.value as? String == target { return }
        // SwiftUI's Form can expose the entire row as a switch. Hit the control,
        // not the label area that XCUIElement.tap() can pick at the row center.
        let center = toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -min(toggle.frame.width / 2, 24), dy: 0))
        center.tap()
        let checked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", target), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [checked], timeout: 4), .completed, file: file, line: line)
    }

    @MainActor
    func testEnglishDubPreferenceIsVisibleWithoutPreviewConfiguration() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_START_ON_SHOWS"]
        app.launch()

        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(app.staticTexts["Preferences"].firstMatch.waitForExistence(timeout: 6))
        let toggle = app.switches["prefer-english-dubs"]
        for _ in 0..<6 {
            if toggle.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(toggle.isHittable)
        XCTAssertTrue(toggle.label.contains("Track English Dubs"))
        XCTAssertEqual(toggle.value as? String, "0", "A fresh install should not opt in")
    }

    @MainActor
    func testContinueWatchingEnglishDubPreferenceMovesKnownFutureEpisodeToComingUp() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_ENGLISH_DUB_SCHEDULE"]
        app.launch()
        let settings = app.buttons["Settings"]
        let original = app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
        let upcoming = app.buttons.matching(NSPredicate(
            format: "label == %@ AND value MATCHES %@", "UI Test Show", "[678] days"
        )).firstMatch

        func openPreference() -> XCUIElement {
            XCTAssertTrue(settings.waitForExistence(timeout: 8))
            settings.tap()
            let preferences = app.staticTexts["Preferences"].firstMatch
            XCTAssertTrue(preferences.waitForExistence(timeout: 6))
            XCTAssertFalse(app.staticTexts["Dub Preview"].exists)
            let toggle = app.switches["prefer-english-dubs"]
            for _ in 0..<6 {
                if toggle.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(toggle.isHittable)
            XCTAssertTrue(toggle.label.contains("Track English Dubs"))
            return toggle
        }

        func closeSettings() {
            let close = app.buttons["Close Settings"]
            XCTAssertTrue(close.waitForExistence(timeout: 6))
            close.tap()
        }

        setSettingsSwitch(openPreference(), on: false)
        closeSettings()
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        XCTAssertFalse(upcoming.exists)

        setSettingsSwitch(openPreference(), on: true)
        closeSettings()
        XCTAssertTrue(app.buttons["Coming Up"].waitForExistence(timeout: 8))
        XCTAssertTrue(upcoming.waitForExistence(timeout: 8), "The matched dub must show only the ordinary countdown in Coming Up.")
        XCTAssertFalse(original.exists)

        setSettingsSwitch(openPreference(), on: false)
        closeSettings()
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        XCTAssertFalse(upcoming.exists)
    }

    @MainActor
    func testContinueWatchingGridQuickWatchAndUndo() throws {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_QUICK_WATCH"]
        app.launch()
        app.buttons["Continue Watching"].tap()
        let second = app.buttons["Mark UI Test Show, Season 1 Episode 2 watched"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.tap()
        XCTAssertTrue(app.buttons["Mark UI Test Show, Season 1 Episode 3 watched"].waitForExistence(timeout: 5))
        app.buttons["Undo marking episode watched"].tap()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        app.terminate()
    }

    @MainActor
    func testCachedSeasonDuringRefreshStandard() throws { verifyCachedSeasonDuringRefresh(accessibility: false) }

    @MainActor
    func testCachedSeasonDuringRefreshAccessibility() throws { verifyCachedSeasonDuringRefresh(accessibility: true) }

    @MainActor
    private func verifyCachedSeasonDuringRefresh(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_DELAY_SEASON_REFRESH"]
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        app.launch()
        let show = app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.press(forDuration: 1)
        let goToShow = app.buttons["Go to Show"]
        XCTAssertTrue(goToShow.waitForExistence(timeout: 3))
        goToShow.tap()
        let episode = app.staticTexts["E1 • Pilot"]
        for _ in 0..<8 {
            if episode.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(episode.isHittable)
        XCTAssertFalse(app.staticTexts["Loading episodes…"].exists)
        capture(app, "Cached episodes while refreshing - \(accessibility)")
        app.terminate()
    }

    @MainActor
    func testSeasonRetryStandard() { verifySeasonRetry(accessibility: false) }

    @MainActor
    func testSeasonRetryAccessibility() { verifySeasonRetry(accessibility: true) }

    @MainActor
    private func verifySeasonRetry(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_FAIL_FIRST_SEASON_LOAD"]
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        app.launch()
        let show = app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.press(forDuration: 1)
        let goToShow = app.buttons["Go to Show"]
        XCTAssertTrue(goToShow.waitForExistence(timeout: 3))
        goToShow.tap()

        let retry = app.buttons["Try Again"]
        for _ in 0..<8 {
            if retry.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(retry.isHittable)
        XCTAssertFalse(app.staticTexts["Loading episodes…"].exists)
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
        let episode = app.staticTexts["E1 • Pilot"]
        for _ in 0..<4 {
            if episode.exists { break }
            app.swipeDown()
        }
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        app.terminate()
    }

    @MainActor
    func testSavedShowsAppearBeforeRefreshStandard() throws {
        verifySavedShowsAppearBeforeRefresh(accessibility: false)
    }

    @MainActor
    func testSavedShowsAppearBeforeRefreshAccessibility() throws {
        verifySavedShowsAppearBeforeRefresh(accessibility: true)
    }

    @MainActor
    private func verifySavedShowsAppearBeforeRefresh(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_LIBRARY_PREVIEW",
                                "UITEST_CLEAR_LIBRARY_PREVIEW", "UITEST_SEEDED_EPISODE_DETAILS"]
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        app.launch()
        let title = app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments.removeAll { $0 == "UITEST_CLEAR_LIBRARY_PREVIEW" }
        app.launchArguments.append("UITEST_DELAY_LIBRARY_REFRESH")
        app.launch()
        XCTAssertTrue(title.waitForExistence(timeout: 2))
        XCTAssertTrue(title.isEnabled)
        XCTAssertFalse(app.staticTexts["Updating Library…"].exists)
        capture(app, "Interactive saved Shows before local refresh - \(accessibility)")
        title.tap()
        XCTAssertTrue(app.staticTexts["S1 E2 • Second Look"].waitForExistence(timeout: 5))
        if #available(iOS 27.0, *) {
            let close = app.buttons["episode-detail-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
            XCTAssertTrue(title.waitForExistence(timeout: 5))
        } else {
            XCTAssertTrue(app.navigationBars.buttons["Shows"].waitForExistence(timeout: 3))
        }
        capture(app, "Saved episode opens during library refresh - \(accessibility)")
        app.terminate()
    }

    @MainActor
    func testColdLaunchShowsStandard() throws {
        verifyColdLaunchShows(accessibility: false)
    }

    @MainActor
    func testColdLaunchShowsAccessibility() throws {
        verifyColdLaunchShows(accessibility: true)
    }

    @MainActor
    private func verifyColdLaunchShows(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_START_ON_SHOWS"]
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        for attempt in 1...2 {
            app.launch()
            XCTAssertTrue(app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
                .waitForExistence(timeout: 10), "Shows must load after cold launch \(attempt)")
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Continue Watching")).count, 1)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                "continue-watching-episode-")).count, 1)
            capture(app, "Cold launch Shows - \(accessibility) - \(attempt)")
            let moviesTab = app.tabBars.buttons["Movies"]
            moviesTab.tap()
            // The system tab bar can resize during the initial selection animation.
            if !app.navigationBars["Movies"].waitForExistence(timeout: 2) { moviesTab.tap() }
            XCTAssertTrue(app.buttons["UI Test Movie"].waitForExistence(timeout: 5))
            let showsTab = app.tabBars.buttons["Shows"]
            showsTab.tap()
            if !app.navigationBars["Shows"].waitForExistence(timeout: 2) { showsTab.tap() }
            XCTAssertTrue(app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
                .waitForExistence(timeout: 5))
            app.terminate()
        }
    }

    @MainActor
    func testShowCollectionUpdatesStandard() throws { try verifyShowCollectionUpdates(accessibility: false) }

    @MainActor
    func testShowCollectionUpdatesAccessibility() throws { try verifyShowCollectionUpdates(accessibility: true) }

    @MainActor
    private func verifyShowCollectionUpdates(accessibility: Bool) throws {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE", "UITEST_SHOW_COLLECTION", "UITEST_START_ON_SHOWS"]
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        app.launch()
        let section = app.buttons["Not Started"]
        XCTAssertTrue(section.waitForExistence(timeout: 10))
        if !section.isHittable { app.swipeUp() }
        section.tap()
        XCTAssertTrue(app.navigationBars["Not Started"].waitForExistence(timeout: 5))
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<4 { scroll.swipeUp() }
        let tiles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Collection Show "))
        let visible = tiles.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.midY > app.frame.minY + 180 && $0.frame.midY < app.frame.maxY - 155 }
        XCTAssertGreaterThanOrEqual(visible.count, 2)
        let target = try XCTUnwrap(visible.first)
        let neighbor = try XCTUnwrap(visible.last)
        let targetLabel = target.label
        let anchor = neighbor.label
        let previousY = neighbor.frame.midY
        XCTAssertNotEqual(targetLabel, anchor)
        target.tap()
        let status = app.buttons["Viewing status: Watchlist"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        status.tap()
        app.buttons["Remove from Watchlist"].tap()
        XCTAssertTrue(app.buttons["Add to Watchlist"].waitForExistence(timeout: 5))
        dismissCatalogDetail(in: app, legacyBackTitle: "Not Started")
        let after = app.buttons[anchor]
        XCTAssertTrue(after.waitForExistence(timeout: 4))
        let removed = app.buttons[targetLabel]
        XCTAssertTrue(removed.waitForNonExistence(timeout: 5))
        XCTAssertTrue(after.isHittable)
        XCTAssertLessThan(abs(after.frame.midY - previousY), 230)
        app.tabBars.buttons["Movies"].tap()
        XCTAssertTrue(app.navigationBars["Movies"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Shows"].tap()
        XCTAssertTrue(app.navigationBars["Not Started"].waitForExistence(timeout: 5))
        XCTAssertTrue(after.isHittable)
        XCTAssertFalse(removed.exists)
    }

    @MainActor
    func testLaunchTabsSearchAccountVisibilityStandard() {
        verifySearchAccountVisibility(accessibility: false)
    }

    @MainActor
    func testLaunchTabsSearchAccountVisibilityAccessibility() {
        verifySearchAccountVisibility(accessibility: true)
    }

    @MainActor
    private func verifySearchAccountVisibility(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_PROVIDER_HEADER", "UITEST_SEARCH_ACCOUNT"]
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        app.launch()

        let nativeSearch = app.tabBars.buttons["Search"]
        let search = nativeSearch.exists ? nativeSearch : app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier == %@", "Search", "magnifyingglass")
        ).firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        XCTAssertTrue(settings.isHittable)
        // Duo uses a side rail well below the regular iPhone's navigation bar.
        // The simulator identifier also catches a misplaced initial toolbar.
        let isDuo = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
            || settings.frame.midY > app.frame.minY + app.frame.height * 0.18
        capture(app, "Search account before activation - \(accessibility)")

        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("F")
        XCTAssertTrue(app.staticTexts["No Results"].waitForExistence(timeout: 8))
        if isDuo {
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            XCTAssertTrue(settings.isHittable, "The pinned account control must remain available while typing")
            // The original regression left the accessible glass control but
            // removed its glyph. Verify central contrast, not just existence.
            XCTAssertTrue(accountGlyphHasContrast(settings.screenshot().image),
                          "The account control must contain a visible person glyph")
        }
        capture(app, "Search account on empty results - \(accessibility)")
        field.typeText("ixture")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search Fixture")).firstMatch.waitForExistence(timeout: 8))
        if isDuo {
            XCTAssertTrue(settings.exists)
            XCTAssertTrue(settings.isHittable, "The account control must survive results replacing the browse view")
        }
        capture(app, "Search account on populated results - \(accessibility)")

        // Reproduce the reported real app-switch lifecycle, not just changing
        // content inside the search tab. Keep the app and its search alive.
        let otherApp = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        // Duo can report multiple apps as runningForeground. Read the app's
        // own toolbar reattachment generation, rather than inferring a scene
        // transition from a process-level foreground state.
        let previousGeneration = isDuo ? settings.value as? String : nil
        if isDuo {
            XCTAssertTrue(previousGeneration?.hasPrefix("Search resume ") == true)
        }
        XCUIDevice.shared.press(.home)
        otherApp.activate()
        XCTAssertTrue(otherApp.wait(for: .runningForeground, timeout: 10))
        if !isDuo {
            XCTAssertNotEqual(app.state, .runningForeground)
        }
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "Fixture", "Returning must preserve the active search")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search Fixture")).firstMatch.waitForExistence(timeout: 8))
        capture(app, "Search account after switching apps - \(accessibility)")

        if isDuo {
            XCTAssertTrue(settings.waitForExistence(timeout: 8))
            let resumed = NSPredicate(format: "value BEGINSWITH %@ AND value != %@",
                                      "Search resume ", previousGeneration ?? "")
            expectation(for: resumed, evaluatedWith: settings)
            waitForExpectations(timeout: 8)
            XCTAssertTrue(settings.isHittable, "Account must remain tappable after returning to active search")
            XCTAssertTrue(accountGlyphHasContrast(settings.screenshot().image),
                          "Original account glyph must stay visible after app switch")
            settings.tap()
            let close = app.buttons["Close Settings"]
            XCTAssertTrue(close.waitForExistence(timeout: 5), "Settings must open after returning to active Duo search")
            close.tap()
        }
        if app.keyboards.firstMatch.exists || !settings.exists || (field.value as? String) == "Fixture" {
            // iOS 27's native X can be unlabeled in the accessibility tree.
            // The captured regular and Duo layouts both put it immediately
            // after the search field, sized to the field's own height.
            let cancel = app.buttons.matching(NSPredicate(
                format: "label IN %@", ["Cancel", "Cancel Search", "Close", "Dismiss Search"]
            )).firstMatch
            if cancel.exists && cancel.isHittable {
                cancel.tap()
            } else {
                XCTAssertTrue(field.exists && field.isHittable)
                field.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                    .withOffset(CGVector(dx: field.frame.height / 2 + 8, dy: 0)).tap()
            }
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search Fixture"))
                .firstMatch.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(settings.isHittable)
        capture(app, "Search account after dismissal - \(accessibility)")
        settings.tap()
        XCTAssertTrue(app.buttons["Close Settings"].waitForExistence(timeout: 5))
    }

    /// Inspect the central portion, excluding the glass rim and highlights.
    /// The original person glyph creates contrasting pixels within the glass.
    private func accountGlyphHasContrast(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        let size = 32
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: size, height: size,
                                          bitsPerComponent: 8, bytesPerRow: size * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size)))
            var luminances: [Double] = []
            for y in 9..<23 {
                for x in 9..<23 {
                    let index = (y * size + x) * 4
                    let red = Double(buffer[index])
                    let green = Double(buffer[index + 1])
                    let blue = Double(buffer[index + 2])
                    luminances.append(0.2126 * red + 0.7152 * green + 0.0722 * blue)
                }
            }
            let sorted = luminances.sorted()
            return sorted[sorted.count * 9 / 10] - sorted[sorted.count / 10] > 70
        }
    }

    @MainActor
    func testLaunchTabsBrowseDiscoveryRowsRecoverIndependently() {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE", "UITEST_PROVIDER_HEADER", "UITEST_DISCOVERY_CROSSFADE",
                               "UITEST_BROWSE_DISCOVERY_RECOVERY"]
        app.launch()
        let tab = app.tabBars.buttons["Search"]
        let search = tab.exists ? tab : app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier == %@", "Search", "magnifyingglass")
        ).firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        let movies = app.scrollViews.firstMatch.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Movies")
        ).firstMatch
        reveal(movies, in: app)
        movies.tap()
        let trending = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Browse Fixture trending")).firstMatch
        XCTAssertTrue(trending.waitForExistence(timeout: 8))
        let slowRetry = app.buttons["discovery-retry-nowPlaying"]
        reveal(slowRetry, in: app)
        XCTAssertTrue(slowRetry.isHittable)
        XCTAssertFalse(app.descendants(matching: .any)["discovery-loading-nowPlaying"].exists)
        let verified = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Browse Fixture nowPlaying")).firstMatch
        XCTAssertTrue(verified.exists, "Timeout should retain already verified titles")
        slowRetry.tap()
        XCTAssertTrue(slowRetry.waitForNonExistence(timeout: 8))
        XCTAssertTrue(verified.exists)

        let failedRetry = app.buttons["discovery-retry-upcoming"]
        reveal(failedRetry, in: app)
        failedRetry.tap()
        XCTAssertTrue(failedRetry.waitForNonExistence(timeout: 8))
        let upcoming = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Browse Fixture upcoming")).firstMatch
        XCTAssertTrue(upcoming.waitForExistence(timeout: 8))
        for collection in ["popular", "topRated"] {
            let available = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Browse Fixture " + collection)).firstMatch
            reveal(available, in: app)
            XCTAssertTrue(available.isHittable)
        }
        capture(app, "Browse rows independently recovered")
    }

    @MainActor
    func testLaunchTabsProviderHeaderKeepsTitleWhileScrolled() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_PROVIDER_HEADER"]
        app.launch()
        let search = app.tabBars.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()

        let provider = app.buttons["Fixture Service"]
        XCTAssertTrue(provider.waitForExistence(timeout: 5))
        provider.tap()
        let scroll = app.scrollViews["provider-results-scroll"]
        let header = app.staticTexts["provider-header-name"]
        let title = app.navigationBars.staticTexts["Fixture Service"]
        let filter = app.buttons["Filters"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(filter.exists)
        XCTAssertFalse(title.exists)
        XCTAssertTrue(scroll.exists)
        scroll.swipeUp()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        scroll.swipeUp()
        XCTAssertTrue(title.exists)
        XCTAssertTrue(filter.exists)
        for _ in 0..<4 {
            if !title.exists { break }
            scroll.swipeDown()
        }
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        XCTAssertTrue(header.isHittable)
        XCTAssertTrue(filter.exists)
    }

    @MainActor
    func testLaunchTabsProviderGridLoadsNextPageAndShowsRecentReleaseRail() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_PROVIDER_HEADER", "UITEST_PROVIDER_PAGINATION"]
        app.launch()
        let nativeSearch = app.tabBars.buttons["Search"]
        let search = nativeSearch.exists ? nativeSearch : app.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()

        let provider = app.buttons["Fixture Service"]
        XCTAssertTrue(provider.waitForExistence(timeout: 5))
        provider.tap()
        XCTAssertTrue(app.staticTexts["Recent Releases"].waitForExistence(timeout: 8))
        let scroll = app.scrollViews["provider-results-scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let next = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Movie Page 2 Title 1")).firstMatch
        for _ in 0..<10 {
            if next.isHittable { break }
            scroll.swipeUp()
        }
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertTrue(next.isHittable)
    }

    @MainActor
    func testWideCatalogMoviesAndShowsUseSharedDetailLayout() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires the automatic media presentation") }
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE"]
        app.launch()
        guard app.frame.width >= 780, app.frame.height >= 500 else {
            throw XCTSkip("Needs unfolded Duo or a wide window")
        }

        func checkPanels() {
            let overview = app.scrollViews["media-detail-overview-panel"]
            let information = app.scrollViews["media-detail-information-panel"]
            XCTAssertTrue(overview.waitForExistence(timeout: 8))
            XCTAssertTrue(information.waitForExistence(timeout: 5))
            XCTAssertEqual(overview.frame.maxX, information.frame.minX, accuracy: 2,
                           "Media detail panes should share the same gutter-free seam as episode detail")
            let paneSpace = overview.frame.width + information.frame.width
            XCTAssertEqual(overview.frame.width, min(max(336, floor(paneSpace * 0.45)), paneSpace - 364), accuracy: 2)
            XCTAssertTrue(overview.staticTexts["Overview"].exists)
        }

        func tab(_ title: String) -> XCUIElement {
            let standard = app.tabBars.buttons[title]
            if standard.exists { return standard }
            let identifier = ["Movies": "film", "Shows": "tv", "Search": "magnifyingglass"][title]
            return app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", title, identifier ?? "")).firstMatch
        }

        func checkTabs(visible: Bool) {
            for name in ["Movies", "Shows", "Search"] {
                XCTAssertEqual(tab(name).isHittable, visible, "\(name) visibility should match the presentation")
            }
        }

        // The fixture can be enriched from an already-cached TMDb entry.
        let movie = app.buttons.matching(NSPredicate(
            format: "label IN %@", ["UI Test Movie", "Léon: The Professional"]
        )).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        movie.tap()
        checkPanels()
        checkTabs(visible: false)
        let close = app.buttons["movie-detail-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(movie.waitForExistence(timeout: 5))
        checkTabs(visible: true)

        app.terminate()
        app.launchArguments = ["UITEST_MODE", "UITEST_START_ON_SHOWS"]
        app.launch()
        let show = app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.press(forDuration: 0.8)
        let showDetails = app.buttons["Go to Show"]
        XCTAssertTrue(showDetails.waitForExistence(timeout: 5))
        showDetails.tap()
        checkPanels()
        checkTabs(visible: false)
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        checkTabs(visible: true)
    }

    @MainActor
    func testEpisodeDetailMenuUsesPlainShareLabel() throws {
        let device = XCUIDevice.shared
        device.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_SEEDED_EPISODE_DETAILS"]
        app.launch()
        guard app.frame.width < 720 else { throw XCTSkip("Needs single-column Episode Detail") }

        let episode = app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.tap()
        XCTAssertTrue(app.staticTexts["S1 E2 • Second Look"].waitForExistence(timeout: 8))
        let menu = app.buttons["episode-detail-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testWideEpisodeUsesTwoPanelsAndKeepsEpisodeNavigation() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires the automatic detail presentation") }
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_QUICK_WATCH", "UITEST_EPISODE_PANE_CREDITS"]
        app.launch()
        guard app.frame.width >= 780, app.frame.height >= 500 else {
            throw XCTSkip("Needs unfolded Duo or a wide window")
        }

        let episode = app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.tap()

        let showPane = app.scrollViews["episode-show-pane"]
        let episodePane = app.scrollViews["episode-selected-pane"]
        XCTAssertTrue(showPane.waitForExistence(timeout: 8))
        XCTAssertTrue(episodePane.waitForExistence(timeout: 5))
        XCTAssertEqual(showPane.frame.maxX, episodePane.frame.minX, accuracy: 2,
                       "The two episode panes should meet without a gutter")
        let initialRow = showPane.buttons["show-pane-episode-1-2"]
        XCTAssertTrue(initialRow.isHittable && initialRow.isSelected)
        XCTAssertEqual(showPane.staticTexts["Seasons"].frame.minX - showPane.frame.minX, 20, accuracy: 2)
        let paneSpace = showPane.frame.width + episodePane.frame.width
        XCTAssertEqual(showPane.frame.width, min(max(336, floor(paneSpace * 0.45)), paneSpace - 364), accuracy: 2)
        XCTAssertTrue(showPane.staticTexts["UI Test Show"].exists)
        XCTAssertTrue(showPane.staticTexts["Watch progress without the network"].exists)
        XCTAssertTrue(showPane.buttons["Viewing status: Watching"].waitForExistence(timeout: 5))
        XCTAssertTrue(showPane.staticTexts["Seasons"].exists)
        let seasons = showPane.scrollViews.firstMatch
        XCTAssertTrue(seasons.exists)
        XCTAssertEqual(seasons.frame.minX, showPane.frame.minX, accuracy: 2)
        XCTAssertEqual(seasons.frame.maxX, showPane.frame.maxX, accuracy: 2,
                       "Season posters should clip at the pane edge, not its text inset")
        XCTAssertFalse(showPane.staticTexts["Overview"].exists)
        XCTAssertFalse(app.buttons["episode-detail-menu"].exists)
        XCTAssertTrue(episodePane.staticTexts["Overview"].exists)
        let banner = episodePane.descendants(matching: .any)["wide-episode-banner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertEqual(banner.frame.minX, episodePane.frame.minX, accuracy: 2)
        XCTAssertEqual(banner.frame.maxX, episodePane.frame.maxX, accuracy: 2)
        let title = episodePane.staticTexts["S1 E2 • Second Look"]
        XCTAssertEqual(title.frame.minX - banner.frame.minX, 20, accuracy: 2)
        let credits = episodePane.scrollViews.firstMatch
        XCTAssertTrue(credits.waitForExistence(timeout: 5))
        XCTAssertEqual(credits.frame.minX, episodePane.frame.minX, accuracy: 2)
        XCTAssertEqual(credits.frame.maxX, episodePane.frame.maxX, accuracy: 2)
        XCTAssertTrue(episodePane.buttons["Mark Watched"].waitForExistence(timeout: 5))
        capture(app, "Show and selected episode side by side")
        let bannerX = banner.frame.minX
        let titleX = title.frame.minX
        let pullStart = episodePane.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.18))
        let pullEnd = episodePane.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.48))
        pullStart.press(forDuration: 0.05, thenDragTo: pullEnd, withVelocity: .slow, thenHoldForDuration: 0.35)
        XCTAssertEqual(banner.frame.minX, bannerX, accuracy: 2)
        XCTAssertEqual(title.frame.minX, titleX, accuracy: 2)

        let next = episodePane.buttons["Next Episode"]
        XCTAssertTrue(next.isHittable)
        next.tap()
        XCTAssertTrue(episodePane.staticTexts["S1 E3 • Third Time"].waitForExistence(timeout: 8))
        episodePane.buttons["Previous Episode"].tap()
        XCTAssertTrue(episodePane.staticTexts["S1 E2 • Second Look"].waitForExistence(timeout: 8))

        let firstEpisode = showPane.buttons["show-pane-episode-1-1"]
        for _ in 0..<6 {
            if firstEpisode.isHittable { break }
            showPane.swipeUp()
        }
        XCTAssertTrue(firstEpisode.isHittable)
        firstEpisode.tap()
        XCTAssertTrue(episodePane.staticTexts["S1 E1 • Pilot"].waitForExistence(timeout: 8))
        XCTAssertTrue(firstEpisode.isHittable, "Selecting an episode must not reset show-pane scrolling")
        XCTAssertTrue(firstEpisode.isSelected)

        let close = app.buttons["episode-detail-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        for (name, identifier) in [("Movies", "film"), ("Shows", "tv"), ("Search", "magnifyingglass")] {
            let tab = app.tabBars.buttons[name]
            let wideTab = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", name, identifier)).firstMatch
            XCTAssertFalse(tab.exists ? tab.isHittable : wideTab.isHittable)
        }
        close.tap()
        XCTAssertTrue(episode.waitForExistence(timeout: 5))

        app.buttons["Continue Watching"].tap()
        let gridEpisode = app.buttons["continue-watching-grid-episode-202"]
        XCTAssertTrue(gridEpisode.waitForExistence(timeout: 8))
        gridEpisode.tap()
        XCTAssertTrue(episodePane.staticTexts["S1 E2 • Second Look"].waitForExistence(timeout: 8))
        XCTAssertTrue(close.waitForExistence(timeout: 5), "Grid tiles must use the shared crossfade presentation")
        close.tap()
        XCTAssertTrue(gridEpisode.waitForExistence(timeout: 5))

    }

    @MainActor
    func testContinueWatchingPreparedPickerStartsAtSelectedRow() throws {
        try checkContinueWatchingPicker(prepared: true)
    }

    @MainActor
    func testContinueWatchingPickerKeepsRestingPositionAndRevealsLaterSelection() throws {
        try checkContinueWatchingPicker(prepared: false)
    }

    @MainActor
    func testWideEpisodePickerPinsSeasonControlsWhileBrowsing() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires the automatic detail presentation") }
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }

        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_QUICK_WATCH", "UITEST_EPISODE_REVEAL",
            "UITEST_SKIP_PICKER_SEED", "UITEST_STICKY_PICKER"
        ]
        app.launch()
        guard app.frame.width >= 780, app.frame.height >= 500 else {
            throw XCTSkip("Needs unfolded Duo or a wide window")
        }

        let title = "The Enchanted Chronicles of an Unexpected Expedition"
        let episode = app.buttons["\(title), Season 1 Episode 13, Continue Watching"]
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.tap()
        let showPane = app.scrollViews["episode-show-pane"]
        XCTAssertTrue(showPane.waitForExistence(timeout: 8))

        let season = app.descendants(matching: .any)["episode-picker-pinned-season"].firstMatch
        XCTAssertFalse(season.exists, "The season posters must remain unpinned at rest")
        let details = app.scrollViews["episode-selected-pane"]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        let originalDetails = details.frame
        let originalTitle = details.staticTexts["S1 E13 • Fixture Episode 13"]
        XCTAssertTrue(originalTitle.exists)
        let pinnedTitle = app.staticTexts["episode-picker-pinned-title"]
        let slightStart = showPane.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.83))
        let slightEnd = showPane.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.63))
        slightStart.press(forDuration: 0.05, thenDragTo: slightEnd, withVelocity: .slow, thenHoldForDuration: 0.30)
        XCTAssertTrue(pinnedTitle.waitForExistence(timeout: 5))
        XCTAssertFalse(season.exists, "The show first pins independently from the season")
        let titleWithoutSeason = pinnedTitle.frame.size
        XCTAssertGreaterThan(titleWithoutSeason.height, 32, "The long show title uses two lines")

        let start = showPane.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.88))
        let end = showPane.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.22))
        for _ in 0..<3 where !season.isHittable {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        guard season.waitForExistence(timeout: 5) else {
            XCTFail("Pinned season is missing: \(String(describing: showPane.value))\n\(app.debugDescription)")
            return
        }
        XCTAssertTrue(season.isHittable)
        XCTAssertEqual(pinnedTitle.frame.width, titleWithoutSeason.width, accuracy: 1)
        XCTAssertEqual(pinnedTitle.frame.height, titleWithoutSeason.height, accuracy: 1)
        XCTAssertTrue(details.exists)
        XCTAssertEqual(details.frame, originalDetails)
        season.tap()
        let nextSeason = app.buttons["Season 2"]
        XCTAssertTrue(nextSeason.waitForExistence(timeout: 5),
                      "A season can be reached without scrolling back to the posters")
        nextSeason.tap()

        let newFirst = showPane.buttons["show-pane-episode-2-1"]
        guard newFirst.waitForExistence(timeout: 8), season.isHittable else {
            XCTFail("Picker bounced out of its docked season: \(String(describing: showPane.value))")
            return
        }
        XCTAssertTrue(newFirst.isHittable, "A short season's first row is visible under the pinned selector")
        XCTAssertGreaterThanOrEqual(newFirst.frame.minY, season.frame.maxY - 4)
        XCTAssertTrue(originalTitle.exists, "Switching seasons in the list must not change the episode on the right")
        XCTAssertEqual(details.frame, originalDetails)
    }

    @MainActor
    private func checkContinueWatchingPicker(prepared: Bool) throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires the automatic detail presentation") }
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_MODE", "UITEST_START_ON_SHOWS", "UITEST_QUICK_WATCH", "UITEST_EPISODE_REVEAL"
        ]
        if !prepared { app.launchArguments.append("UITEST_SKIP_PICKER_SEED") }
        app.launch()
        guard app.frame.width >= 780, app.frame.height >= 500 else {
            throw XCTSkip("Needs unfolded Duo or a wide window")
        }
        let episode = app.buttons["UI Test Show, Season 1 Episode 13, Continue Watching"]
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.tap()

        let showPane = app.scrollViews["episode-show-pane"]
        XCTAssertTrue(showPane.waitForExistence(timeout: 8))
        func waitForSelectedRow(_ row: XCUIElement) {
            let visibleAndSelected = XCTNSPredicateExpectation(
                predicate: NSPredicate { object, _ in
                    guard let row = object as? XCUIElement else { return false }
                    return row.isHittable && row.isSelected
                }, object: row
            )
            wait(for: [visibleAndSelected], timeout: 8)
        }

        let current = showPane.buttons["show-pane-episode-1-13"]
        let first = showPane.buttons["show-pane-episode-1-1"]
        if prepared {
            XCTAssertTrue((showPane.value as? String)?.hasPrefix("Prepared episode list") == true,
                          "Fixture must open from the prepared cache")
            XCTAssertTrue(current.isHittable && current.isSelected, "A prepared picker starts at the selected row")
            XCTAssertFalse(first.isHittable, "The header should be offscreen")
            let tinted = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", "Prepared episode list, poster tint ready"),
                object: showPane
            )
            wait(for: [tinted], timeout: 8)
            XCTAssertTrue(current.isHittable && current.isSelected, "Loading the tint must not move the selection")
            XCTAssertFalse(first.isHittable, "The poster tint must load without scrolling to the header")
        } else {
            XCTAssertTrue(first.waitForExistence(timeout: 8))
            XCTAssertTrue(first.isHittable, "An unprepared picker opens at the resting position")
            XCTAssertFalse(current.isHittable, "Do not reposition an unprepared picker during opening")
        }
        let startingPaneX = showPane.frame.minX
        let startingRowX = (prepared ? current : first).frame.minX
        if prepared {
            for _ in 0..<4 {
                showPane.swipeDown()
                if !current.isHittable { break }
            }
            XCTAssertFalse(current.isHittable, "Browsing independently should not snap back")
        }
        let nextRow = showPane.buttons["show-pane-episode-1-14"]
        XCTAssertFalse(nextRow.isHittable, "The Next Episode target should start offscreen")
        let next = app.scrollViews["episode-selected-pane"].buttons["Next Episode"]
        XCTAssertTrue(next.isHittable && next.isEnabled)
        next.tap()
        waitForSelectedRow(nextRow)
        for _ in 0..<4 {
            showPane.swipeDown()
            if !nextRow.isHittable { break }
        }
        XCTAssertFalse(nextRow.isHittable, "Browsing the picker independently should not snap back")
        let previous = app.scrollViews["episode-selected-pane"].buttons["Previous Episode"]
        XCTAssertTrue(previous.isHittable && previous.isEnabled)
        previous.tap()
        waitForSelectedRow(current)
        XCTAssertEqual(showPane.frame.minX, startingPaneX, accuracy: 1)
        XCTAssertEqual(current.frame.minX, startingRowX, accuracy: 1, "The selected row must keep its leading inset")
    }

    @MainActor
    func testDiscoveryGridAndProviderUseSharedCrossfade() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires the automatic detail presentation") }
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE", "UITEST_PROVIDER_HEADER", "UITEST_DISCOVERY_CROSSFADE"]
        app.launch()

        let standardSearch = app.tabBars.buttons["Search"]
        let search = standardSearch.exists ? standardSearch : app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier == %@", "Search", "magnifyingglass")
        ).firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        let trending = app.buttons["browse-list-trending"]
        XCTAssertTrue(trending.waitForExistence(timeout: 8))
        XCTAssertTrue(trending.label.contains("Trending"))
        trending.tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Trending Fixture")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        item.tap()
        let closeMedia = app.buttons["movie-detail-close"]
        XCTAssertTrue(closeMedia.waitForExistence(timeout: 8))
        XCTAssertFalse(search.isHittable)
        closeMedia.tap()
        XCTAssertTrue(item.waitForExistence(timeout: 5))

        let back = app.navigationBars.buttons["Search"]
        if back.exists {
            back.tap()
        } else {
            let railBack = app.buttons["BackButton"]
            XCTAssertTrue(railBack.waitForExistence(timeout: 5))
            railBack.tap()
        }
        let provider = app.buttons["Fixture Service"]
        XCTAssertTrue(provider.waitForExistence(timeout: 8))
        provider.tap()
        let closeProvider = app.buttons["provider-detail-close"]
        XCTAssertTrue(closeProvider.waitForExistence(timeout: 8))
        XCTAssertFalse(search.isHittable)
        let providerItem = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Provider Fixture 1")).firstMatch
        XCTAssertTrue(providerItem.waitForExistence(timeout: 8))
        providerItem.tap()
        XCTAssertTrue(closeMedia.waitForExistence(timeout: 8))
        closeMedia.tap()
        XCTAssertTrue(providerItem.waitForExistence(timeout: 8))
        XCTAssertTrue(closeProvider.isHittable)
        closeProvider.tap()
        XCTAssertTrue(provider.waitForExistence(timeout: 8))
        XCTAssertTrue(search.isHittable)
    }

    @MainActor
    func testLaunchTabsBrowseListCrossfadeKeepsNativeNavigationStandard() throws {
        try verifyBrowseListNavigation(accessibility: false)
    }

    @MainActor
    func testLaunchTabsBrowseListCrossfadeKeepsNativeNavigationAccessibility() throws {
        try verifyBrowseListNavigation(accessibility: true)
    }

    @MainActor
    private func verifyBrowseListNavigation(accessibility: Bool) throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires native crossfade support") }
        let device = XCUIDevice.shared
        device.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE", "UITEST_PROVIDER_HEADER", "UITEST_DISCOVERY_CROSSFADE",
                               "UITEST_SEARCH_ACCOUNT", "UITEST_BROWSE_LIST_TRANSITIONS"]
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        app.launch()

        let standardSearch = app.tabBars.buttons["Search"]
        let search = standardSearch.exists ? standardSearch : app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier == %@", "Search", "magnifyingglass")
        ).firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        let rootSettings = app.buttons["Settings"]
        XCTAssertTrue(rootSettings.waitForExistence(timeout: 8))
        let isDuo = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
            || rootSettings.frame.midY > app.frame.minY + app.frame.height * 0.18
        let routes = [
            ("trending", "Trending", "Trending Fixture"),
            ("services", "Services", "Fixture Service"),
            ("movies", "Movies", "Browse Fixture Movie"),
            ("shows", "Shows", "Browse Fixture Show"),
        ]
        for (identifier, title, fixture) in routes {
            func mark(_ action: String) {
                print("BROWSE_TRANSITION \(identifier) \(action) \(Date().timeIntervalSince1970)")
            }
            mark("route-start")
            let source = app.buttons["browse-list-" + identifier]
            reveal(source, in: app)
            XCTAssertTrue(source.isHittable)
            let sourceY = source.frame.midY
            let destination = app.navigationBars[title]
            let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", fixture)).firstMatch

            func assertDestination() {
                XCTAssertTrue(destination.waitForExistence(timeout: 8), title)
                XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 8), fixture)
                XCTAssertFalse(source.isHittable, "Only the native destination should be interactive")
                XCTAssertFalse(app.buttons["movie-detail-close"].exists)
                XCTAssertFalse(app.buttons["provider-detail-close"].exists)
            }
            func assertReturn(_ phase: String) {
                let returned = source.wait(for: \.isHittable, toEqual: true, timeout: 8)
                if !returned {
                    // A failed swipe and a successful pop to an offscreen
                    // source are distinct: record the actual post-gesture
                    // hierarchy state and a screenshot before asserting.
                    let sourceExists = source.exists
                    let destinationExists = destination.exists
                    let fixtureExists = item.exists
                    print("BROWSE_RETURN_FAILURE \(identifier) \(phase) destination=\(destinationExists) source=\(sourceExists) fixture=\(fixtureExists) appFrame=\(app.frame)")
                    if sourceExists {
                        print("BROWSE_RETURN_FAILURE_SOURCE_FRAME \(identifier) \(source.frame)")
                    }
                    capture(app, "Browse " + title + " " + phase + " return failure")
                }
                XCTAssertTrue(returned, title)
                XCTAssertTrue(destination.waitForNonExistence(timeout: 5), title)
                XCTAssertLessThanOrEqual(abs(source.frame.midY - sourceY), 48,
                                         "Returning from a list must preserve the Browse scroll position")
            }

            mark("push-start")
            source.tap()
            assertDestination()
            mark("push-settled")
            capture(app, "Browse " + title + " destination")
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.48))
            let short = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.48))
            mark("cancel-swipe-start")
            edge.press(forDuration: 0.05, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.3)
            mark("cancel-swipe-released")
            assertDestination()
            mark("cancel-swipe-settled")
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.48))
            mark("complete-swipe-start")
            edge.press(forDuration: 0.04, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.05)
            mark("complete-swipe-released")
            assertReturn("complete-swipe")
            mark("complete-swipe-settled")

            mark("repeat-push-start")
            source.tap()
            assertDestination()
            mark("repeat-push-settled")
            mark("back-start")
            tapNativeBack(in: app, to: "Search")
            assertReturn("back")
            mark("back-settled")
            mark("route-end")
        }

        let field = app.searchFields.firstMatch
        for _ in 0..<6 where !field.isHittable { app.swipeDown() }
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText("Fixture")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Search Fixture"))
            .firstMatch.waitForExistence(timeout: 8))
        // The separate Search account suite verifies the glyph, real app
        // reactivation, native dismissal and Settings interaction; this check
        // confirms the four list routes did not break the existing search.
        if isDuo { XCTAssertTrue(rootSettings.isHittable) }
    }

    @MainActor
    func testLaunchTabsArtworkReturnPreviewKeepsNativeBack() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_ARTWORK_RETURN_PREVIEW", "UITEST_PROVIDER_HEADER"]
        app.launch()

        let movieTile = app.buttons["UI Test Movie"]
        XCTAssertTrue(movieTile.waitForExistence(timeout: 10))
        movieTile.tap()
        let status = app.buttons["Viewing status: Watchlist"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        verifyArtworkReturn(in: app, destination: status, source: movieTile, backLabel: "Movies")

        let tabSearch = app.tabBars.buttons["Search"]
        let search = tabSearch.exists ? tabSearch : app.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(search.isHittable)
        search.tap()
        let provider = app.buttons["Fixture Service"]
        XCTAssertTrue(provider.waitForExistence(timeout: 5))
        provider.tap()
        let header = app.staticTexts["provider-header-name"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Filters"].exists)
        // Anchor the edge drag to the visible header, clear of the scrolling poster rows.
        let viewport = app.frame
        let headerY = (header.frame.midY - viewport.minY) / viewport.height
        verifyArtworkReturn(in: app, destination: header, source: provider, backLabel: "Search", edgeHeight: headerY)
    }

    @MainActor
    private func verifyArtworkReturn(
        in app: XCUIApplication, destination: XCUIElement, source: XCUIElement, backLabel: String,
        edgeHeight: CGFloat = 0.48
    ) {
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: edgeHeight))
        let short = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: edgeHeight))
        edge.press(forDuration: 0.05, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(destination.waitForExistence(timeout: 5))

        // Wait for the cancelled pop to settle before committing a full swipe.
        XCTAssertTrue(destination.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: edgeHeight))
        edge.press(forDuration: 0.04, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.05)
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(destination.waitForNonExistence(timeout: 5))

        source.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        // Unfolded Duo puts the system Back button outside the navigation bar.
        let labeledBack = app.navigationBars.buttons[backLabel]
        let railBack = app.buttons["BackButton"]
        let back = labeledBack.exists ? labeledBack :
            (railBack.exists ? railBack : app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(destination.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testLaunchTabsSavedMovieKeepsSummaryWhenExactCatalogIDIsMissing() {
        verifySavedMovieSupport(accessibility: false)
    }

    @MainActor
    func testLaunchTabsSavedMovieSupportAccessibility() {
        verifySavedMovieSupport(accessibility: true)
    }

    @MainActor
    private func verifySavedMovieSupport(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_SAVED_MOVIE_CATALOG_404"]
        if accessibility {
            app.launchArguments += ["UITEST_ACCESSIBILITY_TEXT", "-UIPreferredContentSizeCategoryName",
                                    "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
        }
        app.launch()
        let savedTile = app.buttons["UI Test Movie"]
        XCTAssertTrue(savedTile.waitForExistence(timeout: 8))
        savedTile.tap()

        let unavailable = app.staticTexts["Catalog Details Unavailable"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["UI Test Movie"].exists)
        XCTAssertTrue(app.staticTexts["The catalog couldn’t find this saved movie ID. Your saved entry hasn’t changed."].exists)
        reveal(app.buttons["Retry Catalog Lookup"], in: app)
        app.buttons["Retry Catalog Lookup"].tap()
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        reveal(app.buttons["Copy Catalog Details"], in: app)
        app.buttons["Copy Catalog Details"].tap()
        let copied = app.alerts["Catalog details copied"]
        XCTAssertTrue(copied.waitForExistence(timeout: 5))
        copied.buttons["OK"].tap()

        if #available(iOS 27.0, *) {
            let close = app.buttons["movie-detail-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
        } else {
            let back = app.navigationBars.buttons["BackButton"]
            (back.exists ? back : app.navigationBars.buttons.firstMatch).tap()
        }
        XCTAssertTrue(savedTile.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "UI Test Movie").count, 1)
        app.buttons["Settings"].tap()
        let about = app.buttons["settings-about"]
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        reveal(about, in: app)
        about.tap()
        XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 5))
        let support = app.buttons["about-support"]
        reveal(support, in: app)
        support.tap()
        XCTAssertTrue(app.navigationBars["Contact Support"].waitForExistence(timeout: 5))
        let copy = app.buttons["Copy Catalog Details"]
        reveal(copy, in: app)
        copy.tap()
        XCTAssertTrue(copied.waitForExistence(timeout: 5))
        copied.buttons["OK"].tap()
    }

    @MainActor
    func testLaunchTabsMoviesSeparateDatedUpcomingAndUnknownReleases() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_MOVIE_RELEASE_GROUPS"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Coming Up"].waitForExistence(timeout: 8))
        let soon = app.buttons["Soon Catalog Release"]
        let later = app.buttons["Later Catalog Release"]
        let undated = app.buttons["Planned With No Date"]
        XCTAssertTrue(soon.exists, "A legacy catalog day must be grouped before opening Details")
        XCTAssertTrue(later.exists)
        XCTAssertTrue(undated.exists)
        XCTAssertLessThan(soon.frame.minX, later.frame.minX,
                          "The later local public release must sort after Soon despite its earlier global date")
        XCTAssertLessThan(later.frame.minX, undated.frame.minX)
        let countdown = app.staticTexts["3 days"].firstMatch
        XCTAssertTrue(countdown.exists)
        XCTAssertLessThan(abs(countdown.frame.minX - soon.frame.minX), 28, "Coming Up uses the shared left pill")
        XCTAssertTrue(app.staticTexts["TBA"].exists, "An announced movie with no release date or year should use TBA")
        XCTAssertEqual(app.buttons.matching(identifier: "Planned With No Date").count, 1)
        XCTAssertTrue(app.staticTexts["To Watch"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "UI Test Movie").count, 1)
        for _ in 0..<3 {
            if app.buttons["Unclassified Catalog Movie"].isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["Unknown Release"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "Unclassified Catalog Movie").count, 1)
        XCTAssertTrue(app.buttons["Watched"].exists)
    }

    @MainActor
    func testLaunchTabsConfirmedMissingMovieIsSeparateAndRetryRestoresSameSavedTile() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_UNAVAILABLE_SAVED_MOVIES"]
        app.launch()

        let pending = app.buttons["actionable-movie-410032"]
        XCTAssertTrue(pending.waitForExistence(timeout: 8))
        XCTAssertEqual(pending.label, "Single Miss Catalog Fixture")
        XCTAssertTrue(pending.isHittable, "A single missing observation must leave the saved tile actionable")
        let actionable = app.buttons.matching(identifier: "actionable-movie-410031")
        XCTAssertEqual(actionable.count, 0)
        let unavailable = app.staticTexts["saved-movies-unavailable"]
        for _ in 0..<5 {
            if unavailable.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(unavailable.isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["unavailable-movie-410031"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Remove Recoverable Catalog Fixture"].exists)
        app.buttons["Retry Recoverable Catalog Fixture"].tap()

        XCTAssertTrue(unavailable.waitForNonExistence(timeout: 8))
        let recovered = actionable.firstMatch
        let toWatch = app.staticTexts["To Watch"]
        let movieScroll = app.scrollViews.firstMatch
        XCTAssertTrue(movieScroll.exists)
        // Retry removes the bottom section and can leave Movies at its old scroll
        // anchor. Return to To Watch and materialize both tiles in the lazy grid.
        for _ in 0..<8 {
            if toWatch.isHittable && recovered.isHittable && pending.isHittable { break }
            movieScroll.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(toWatch.isHittable, "Return to the actionable To Watch section")
        XCTAssertTrue(recovered.isHittable, "The original saved movie must return to the actionable grid")
        XCTAssertEqual(actionable.count, 1)
        XCTAssertTrue(pending.isHittable, "Retrying a different movie must not quarantine this single-miss tile")
        XCTAssertEqual(pending.label, "Single Miss Catalog Fixture")
        XCTAssertFalse(app.descendants(matching: .any)["unavailable-movie-410032"].firstMatch.exists)
    }

    /// iOS 27.3 can expose the native control as BackButton/Back
    /// instead of its destination title; unfolded Duo can put it outside
    /// a navigation bar entirely. Never tap an arbitrary toolbar button.
    @MainActor
    private func tapNativeBack(in app: XCUIApplication, to title: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let titled = app.navigationBars.buttons[title]
        let native = app.buttons.matching(identifier: "BackButton")
        let existing = native.allElementsBoundByIndex.first(where: { $0.isHittable && $0.isEnabled })
        let candidate: XCUIElement
        if let existing {
            candidate = existing
        } else if titled.exists && titled.isHittable && titled.isEnabled {
            candidate = titled
        } else {
            XCTAssertTrue(native.firstMatch.waitForExistence(timeout: 5), "Missing native back control for \(title)",
                          file: file, line: line)
            guard let visible = native.allElementsBoundByIndex.first(where: { $0.isHittable && $0.isEnabled }) else {
                XCTFail("Native back control for \(title) is not actionable", file: file, line: line)
                return
            }
            candidate = visible
        }
        XCTAssertTrue(candidate.isHittable && candidate.isEnabled, file: file, line: line)
        candidate.tap()
    }

    @MainActor
    private func dismissCatalogDetail(in app: XCUIApplication, legacyBackTitle: String) {
        if #available(iOS 27.0, *) {
            let close = app.buttons["movie-detail-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
        } else {
            app.navigationBars.buttons[legacyBackTitle].tap()
        }
    }

    @MainActor
    func testStandaloneMovieRecommendationsAppearAfterApproachingEndOfDetail() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_MORE_LIKE_THIS"]
        app.launch()
        let movie = app.buttons["UI Test Movie"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        movie.tap()

        let first = app.buttons["movie-recommendation-part-102"]
        for _ in 0 ..< 6 where !first.isHittable { app.swipeUp() }
        XCTAssertTrue(first.isHittable)
        expectation(for: NSPredicate(format: "label CONTAINS %@", ", Watched"), evaluatedWith: first)
        waitForExpectations(timeout: 5)
        let unwatched = app.buttons["movie-recommendation-part-103"]
        XCTAssertTrue(unwatched.exists)
        XCTAssertFalse(unwatched.label.contains(", Watched"))
        XCTAssertTrue(app.staticTexts["movie-recommendations-heading"].exists)
        XCTAssertFalse(app.staticTexts["movie-collection-heading"].exists)
        XCTAssertFalse(app.buttons["movie-collection-metric"].exists)
    }

    @MainActor
    func testMediaDetailTrailersStandard() { verifyTrailers(accessibility: false) }

    @MainActor
    func testMediaDetailTrailersAccessibility() { verifyTrailers(accessibility: true) }

    @MainActor
    private func verifyTrailers(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_MULTIPLE_TRAILERS"]
        if accessibility {
            app.launchArguments += ["UITEST_ACCESSIBILITY_TEXT", "-UIPreferredContentSizeCategoryName",
                                    "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
        }
        app.launch()

        let movie = app.buttons["UI Test Movie"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        movie.tap()
        let more = app.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 8))
        more.tap()

        let trailers = app.buttons["Trailers"]
        XCTAssertTrue(trailers.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Watch Trailer"].exists)
        XCTAssertFalse(app.buttons["More Trailers"].exists)
        XCTAssertFalse(app.buttons["Copy Catalog Details"].exists)
        trailers.tap()
        let main = app.buttons["Main Trailer"]
        let alternate = app.buttons["Fixture Alternate Trailer"]
        XCTAssertTrue(main.waitForExistence(timeout: 5))
        XCTAssertTrue(alternate.waitForExistence(timeout: 5))
        XCTAssertLessThan(main.frame.minY, alternate.frame.minY)
        for row in [main, alternate] {
            row.tap()
            let close = app.buttons["trailer-player-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
            XCTAssertTrue(main.waitForExistence(timeout: 5))
        }
        app.buttons["Done"].tap()
        XCTAssertTrue(more.waitForExistence(timeout: 5))
    }

    @MainActor
    func testMediaDetailOmitsTrailerActionsWithoutPlayableVideos() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_MORE_LIKE_THIS"]
        app.launch()
        let movie = app.buttons["UI Test Movie"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        movie.tap()
        let more = app.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Watch Trailer"].exists)
        XCTAssertFalse(app.buttons["Trailers"].exists)
    }

    @MainActor
    func testMediaDetailSingleTrailerPlaysImmediately() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_SINGLE_TRAILER"]
        app.launch()
        let movie = app.buttons["UI Test Movie"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        movie.tap()
        let more = app.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let watch = app.buttons["Watch Trailer"]
        XCTAssertTrue(watch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Trailers"].exists)
        watch.tap()
        XCTAssertTrue(app.buttons["trailer-player-close"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testMovieCollectionOpensSiblingAndReturnsToOriginalDetail() throws {
        try verifyMovieCollectionWatchedPosters(navigateSibling: true)
    }

    @MainActor
    private func verifyMovieCollectionWatchedPosters(navigateSibling: Bool) throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Requires the shared crossfade cover") }
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_MOVIE_COLLECTION", "-appTheme", "2"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }
        let original = app.buttons["UI Test Movie"]
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        original.tap()

        let metric = app.buttons["movie-collection-metric"]
        for _ in 0 ..< 3 where !metric.isHittable { app.swipeUp() }
        XCTAssertTrue(metric.isHittable)
        XCTAssertTrue(metric.label.contains("3 films"))
        metric.tap()

        let sibling = app.buttons["movie-collection-part-102"]
        XCTAssertTrue(sibling.waitForExistence(timeout: 5))
        XCTAssertTrue(sibling.isHittable)
        XCTAssertTrue(app.staticTexts["movie-collection-heading"].exists)
        XCTAssertFalse(app.buttons["movie-collection-part-101"].exists)
        let watched = NSPredicate(format: "label CONTAINS %@", "Watched")
        expectation(for: watched, evaluatedWith: sibling)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(sibling.label.contains("2022"))
        let unwatched = app.buttons["movie-collection-part-103"]
        XCTAssertTrue(unwatched.waitForExistence(timeout: 5))
        XCTAssertTrue(unwatched.label.contains("TBA"))
        XCTAssertFalse(unwatched.label.contains(", Watched"))
        capture(app, "Movie collection title and poster badges")
        XCTAssertTrue(app.frame.contains(watchedBadgeScreenCrop(sibling)),
                      "Collection watched crop must be fully visible before measuring it")
        XCTAssertTrue(app.frame.contains(watchedBadgeScreenCrop(unwatched)),
                      "Collection unwatched crop must be fully visible before measuring it")
        let collectionWatched = sibling.screenshot()
        attachPosterContrastProof(collectionWatched, name: "Collection bright watched poster")
        assertWatchedGlyph(collectionWatched.image, accessible: false, context: "Collection bright artwork")
        XCTAssertNil(watchedGlyphContrast(unwatched.screenshot().image),
                     "Collection unwatched poster must not gain a green mark")
        guard navigateSibling else { return }
        sibling.tap()

        let destination = app.staticTexts["UI Test Watched Movie"]
        XCTAssertTrue(destination.waitForExistence(timeout: 8))
        let close = app.buttons.matching(identifier: "movie-detail-close").allElementsBoundByIndex.last
        let closeButton = try XCTUnwrap(close)
        XCTAssertTrue(closeButton.isHittable)
        closeButton.tap()
        XCTAssertTrue(sibling.waitForExistence(timeout: 8))
    }

    @MainActor
    func testLaunchTabsMovieCreditScenesPresentOnlyWhenKnown() {
        for (theme, accessibility) in [("light", false), ("dark", false), ("dark", true)] {
            verifyMovieCreditScenes(theme: theme, accessibility: accessibility)
        }
    }

    @MainActor
    private func verifyMovieCreditScenes(theme: String, accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_CREDIT_SCENES", "-appTheme", theme == "dark" ? "2" : "1"]
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }

        let movie = app.buttons["UI Test Movie"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        movie.tap()
        let metadata = app.scrollViews["detail-metadata-strip"]
        let indicator = app.descendants(matching: .any).matching(identifier: "movie-credit-scenes").firstMatch
        for _ in 0..<5 where !metadata.isHittable { app.swipeUp() }
        XCTAssertTrue(metadata.waitForExistence(timeout: 8))
        XCTAssertTrue(metadata.isHittable)
        // The new metric is part of the horizontal rail, not a separate row.
        for _ in 0..<6 where !indicator.isHittable { metadata.swipeLeft() }
        XCTAssertTrue(indicator.waitForExistence(timeout: 8))
        XCTAssertTrue(indicator.isHittable)
        XCTAssertEqual(indicator.label, "Mid- and Post-Credits Scenes")
        XCTAssertTrue(metadata.frame.contains(CGPoint(x: indicator.frame.midX, y: indicator.frame.midY)))
        capture(app, "Credit scenes metadata rail - \(theme) - \(accessibility)")
        dismissCatalogDetail(in: app, legacyBackTitle: "Movies")
        let watched = app.buttons["Watched"]
        if !watched.isHittable { app.swipeUp() }
        watched.tap()
        let unknownMovie = app.buttons["UI Test Watched Movie"]
        XCTAssertTrue(unknownMovie.waitForExistence(timeout: 8))
        unknownMovie.tap()
        XCTAssertTrue(app.buttons["Viewing status: Watched"].waitForExistence(timeout: 8))
        XCTAssertFalse(indicator.exists)
    }

    @MainActor
    func testLaunchTabsDiscoveryWatchedPosterBadgesUpdateFromHistory() throws {
        // Capture the actual Collection entry point before starting the
        // independent Browse/Search appearance cases.
        try verifyMovieCollectionWatchedPosters(navigateSibling: false)
        for (theme, accessibility) in [("light", false), ("dark", false), ("dark", true)] {
            verifyDiscoveryWatchedPosterBadges(theme: theme, accessibility: accessibility)
        }
    }

    @MainActor
    private func verifyDiscoveryWatchedPosterBadges(theme: String, accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE", "UITEST_WATCHED_POSTERS", "-appTheme", theme == "dark" ? "2" : "1"]
        if accessibility {
            app.launchArguments += ["UITEST_ACCESSIBILITY_TEXT", "UITEST_POSTER_BADGE_ACCESSIBILITY"]
        }
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }
        let native = app.tabBars.buttons["Search"]
        let search = native.exists ? native : app.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier == %@", "Search", "magnifyingglass")
        ).firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()

        func poster(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }
        let watched = poster("Fixture Watched Movie")
        let unwatched = poster("Fixture Unwatched Movie")
        let partialShow = poster("Fixture Partial Show")
        let hasWatchedValue = NSPredicate(format: "value == %@", "Watched")
        XCTAssertTrue(watched.waitForExistence(timeout: 8))
        // A cold Browse accessibility snapshot took over seven seconds
        // on the regular iPhone runner. Reacquire the same exact predicate.
        let browseWatched = poster("Fixture Watched Movie")
        expectation(for: hasWatchedValue, evaluatedWith: browseWatched)
        waitForExpectations(timeout: 15)
        XCTAssertEqual(browseWatched.value as? String, "Watched")
        XCTAssertTrue(unwatched.exists)
        XCTAssertNotEqual(unwatched.value as? String, "Watched")
        capture(app, "Browse watched poster badge - \(theme) - \(accessibility)")
        let brightScreenshot = browseWatched.screenshot()
        let darkUnwatchedScreenshot = unwatched.screenshot()
        attachPosterContrastProof(brightScreenshot, name: "Bright watched - \(theme) - \(accessibility)")
        attachPosterContrastProof(darkUnwatchedScreenshot, name: "Dark unwatched - \(theme) - \(accessibility)")
        assertWatchedGlyph(brightScreenshot.image, accessible: accessibility, context: "Browse bright artwork - \(theme)")
        XCTAssertNil(watchedGlyphContrast(darkUnwatchedScreenshot.image),
                     "An unwatched poster must not gain a green badge")

        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Fixture")
        XCTAssertTrue(partialShow.waitForExistence(timeout: 8))
        // The native search replaces the discovery poster hierarchy. Query
        // the new result rather than reusing the previously resolved Browse
        // element. On folded Duo with accessibility text, a single XCUI
        // snapshot can take over five seconds during keyboard presentation.
        // Keep the same exact watched-state predicate, with enough bounded
        // time for a new snapshot and actual state publication.
        let searchWatched = poster("Fixture Watched Movie")
        XCTAssertTrue(searchWatched.waitForExistence(timeout: 8))
        expectation(for: hasWatchedValue, evaluatedWith: searchWatched)
        waitForExpectations(timeout: 15)
        XCTAssertEqual(searchWatched.value as? String, "Watched")
        XCTAssertNotEqual(partialShow.value as? String, "Completed")
        XCTAssertNotEqual(unwatched.value as? String, "Watched")
        capture(app, "Search watched poster badge - \(theme) - \(accessibility)")
        reveal(unwatched, in: app)
        unwatched.tap()
        let status = app.buttons["Viewing status: Watchlist"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        status.tap()
        let mark = app.buttons["Mark as Watched"]
        XCTAssertTrue(mark.waitForExistence(timeout: 5))
        mark.tap()
        XCTAssertTrue(app.buttons["Viewing status: Watched"].waitForExistence(timeout: 8))
        dismissCatalogDetail(in: app, legacyBackTitle: "Search")
        XCTAssertTrue(unwatched.waitForExistence(timeout: 8))
        expectation(for: hasWatchedValue, evaluatedWith: unwatched)
        waitForExpectations(timeout: 8)
        reveal(unwatched, in: app)
        // A partially reachable tile is not necessarily an entirely visible
        // poster. On folded Duo at accessibility text sizes, the native
        // keyboard can cover exactly the badge region after returning from
        // detail. Keep the search results and submit the search using the
        // real keyboard return action before sampling any occluded pixels.
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists && keyboard.frame.intersects(watchedBadgeScreenCrop(unwatched)) {
            capture(app, "Keyboard occludes watched crop - \(theme) - \(accessibility)")
            let searchKey = keyboard.descendants(matching: .any).matching(NSPredicate(
                format: "label ==[c] %@ OR identifier ==[c] %@", "Search", "Search"
            )).firstMatch
            if searchKey.exists && searchKey.isHittable {
                searchKey.tap()
            } else {
                field.typeText("\n")
            }
            let keyboardDismissed = keyboard.waitForNonExistence(timeout: 5)
            capture(app, "Search submitted after watched update - \(theme) - \(accessibility)")
            XCTAssertTrue(keyboardDismissed,
                          "Submit the native search to uncover the poster without clearing its query")
        }
        XCTAssertEqual(field.value as? String, "Fixture", "The active search must be preserved")
        XCTAssertTrue(unwatched.waitForExistence(timeout: 5))
        XCTAssertEqual(unwatched.value as? String, "Watched", "The updated poster must remain watched in search")
        let badgeCrop = watchedBadgeScreenCrop(unwatched)
        XCTAssertTrue(app.frame.contains(badgeCrop), "The full watched badge crop must be visible on screen")
        XCTAssertFalse(keyboard.exists && keyboard.frame.intersects(badgeCrop),
                       "Do not measure a badge through an occluding keyboard")
        capture(app, "Watched history updated - \(theme) - \(accessibility)")
        let darkWatchedScreenshot = unwatched.screenshot()
        attachPosterContrastProof(darkWatchedScreenshot, name: "Dark watched - \(theme) - \(accessibility)")
        assertWatchedGlyph(darkWatchedScreenshot.image, accessible: accessibility, context: "Search dark artwork - \(theme)")
    }

    /// The same 18pt crop used by the pixel sampler, in screen coordinates.
    /// Captions may extend the accessibility element below the poster.
    @MainActor
    private func watchedBadgeScreenCrop(_ element: XCUIElement) -> CGRect {
        let frame = element.frame
        let posterHeight = min(frame.height, frame.width * 1.5)
        return CGRect(x: frame.maxX - 21, y: frame.minY + posterHeight - 21, width: 18, height: 18)
    }

    /// Preserve the exact sampled element before asserting, including failures,
    /// so the rendered material and sample geometry can be independently audited.
    private func attachPosterContrastProof(_ screenshot: XCUIScreenshot, name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Normal artwork-dependent glass intentionally has no added outline:
    /// retain rendered samples and report actual direct contrast, without
    /// claiming a universal ratio. Accessibility material must meet 3:1.
    private func assertWatchedGlyph(_ image: UIImage, accessible: Bool, context: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let ratio = watchedGlyphContrast(image)
        XCTAssertNotNil(ratio, "A visible saturated green glyph is required: \(context)", file: file, line: line)
        if let ratio {
            print("Watched glyph direct contrast (\(context), accessibility: \(accessible)): \(ratio):1")
            if accessible {
                XCTAssertGreaterThanOrEqual(ratio, 3, "Accessible neutral fallback must contrast", file: file, line: line)
            }
        }
    }

    /// Crop the existing bottom-right badge within the poster, excluding the
    /// caption and rim. The synthetic poster has no green artwork. Compare
    /// saturated green symbol pixels to the surrounding neutral badge pixels.
    private func watchedGlyphContrast(_ image: UIImage) -> Double? {
        guard let cg = image.cgImage, image.size.width > 0 else { return nil }
        let scale = CGFloat(cg.width) / image.size.width
        let posterHeight = min(CGFloat(cg.height), CGFloat(cg.width) * 1.5)
        let bounds = CGRect(x: CGFloat(cg.width) - 21 * scale, y: posterHeight - 21 * scale,
                            width: 18 * scale, height: 18 * scale).integral
        guard let crop = cg.cropping(to: bounds) else { return nil }
        let size = 36
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        return pixels.withUnsafeMutableBytes { buffer -> Double? in
            guard let context = CGContext(data: buffer.baseAddress, width: size, height: size,
                                          bitsPerComponent: 8, bytesPerRow: size * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size)))
            func linear(_ value: Double) -> Double {
                let component = value / 255
                return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
            }
            var glyph: [Double] = [], neutral: [Double] = []
            for y in 0..<size {
                for x in 0..<size {
                    let i = (y * size + x) * 4
                    let r = Double(buffer[i]), g = Double(buffer[i + 1]), b = Double(buffer[i + 2])
                    let distance = hypot(Double(x) - 17.5, Double(y) - 17.5)
                    let luma = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
                    if distance < 13, g - r > 22, g - b > 16 {
                        glyph.append(luma)
                    } else if distance >= 10 && distance <= 15 && g - r < 16 && g - b < 16 {
                        neutral.append(luma)
                    }
                }
            }
            guard glyph.count >= 12, neutral.count >= 20 else { return nil }
            let fg = glyph.sorted()[glyph.count / 2], bg = neutral.sorted()[neutral.count / 2]
            func ratio(_ a: Double, _ b: Double) -> Double {
                (max(a, b) + 0.05) / (min(a, b) + 0.05)
            }
            return ratio(fg, bg)
        }
    }

    @MainActor
    func testLaunchTabsAndMovieDetail() throws {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_SEEDED_EPISODE_DETAILS"]
        app.launch()

        let moviesTab = app.tabBars.buttons["Movies"]
        let showsTab = app.tabBars.buttons["Shows"]
        let searchTab = app.tabBars.buttons["Search"]

        XCTAssertTrue(moviesTab.waitForExistence(timeout: 5))
        XCTAssertTrue(showsTab.exists)
        XCTAssertTrue(searchTab.exists)
        XCTAssertTrue(app.buttons["Watched"].waitForExistence(timeout: 5))

        let movieTile = app.buttons["UI Test Movie"]
        XCTAssertTrue(movieTile.waitForExistence(timeout: 5))
        movieTile.tap()

        let status = app.buttons["Viewing status: Watchlist"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        status.tap()
        XCTAssertTrue(app.buttons["Remove from Watchlist"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Mark as Watched"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        dismissCatalogDetail(in: app, legacyBackTitle: "Movies")
        XCTAssertTrue(movieTile.waitForExistence(timeout: 5))

        movieTile.tap()
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        let leadingEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.48))
        let swipeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.48))
        if #available(iOS 27.0, *) {
            XCTAssertFalse(moviesTab.isHittable)
            dismissCatalogDetail(in: app, legacyBackTitle: "Movies")
        } else {
            leadingEdge.press(forDuration: 0.05, thenDragTo: swipeEnd)
        }
        XCTAssertTrue(movieTile.waitForExistence(timeout: 5))
        XCTAssertFalse(status.exists)

        movieTile.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Mark as Watched"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remove from Watchlist"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()

        let watchedSection = app.buttons["Watched"]
        if !watchedSection.isHittable { app.swipeUp() }
        watchedSection.tap()
        let collectionPoster = app.buttons["UI Test Watched Movie"]
        XCTAssertTrue(collectionPoster.waitForExistence(timeout: 5))
        collectionPoster.tap()
        XCTAssertTrue(app.buttons["Viewing status: Watched"].waitForExistence(timeout: 5))
        dismissCatalogDetail(in: app, legacyBackTitle: "Watched")
        XCTAssertTrue(collectionPoster.waitForExistence(timeout: 5))
        tapNativeBack(in: app, to: "Movies")
        XCTAssertTrue(movieTile.waitForExistence(timeout: 5), "Back must return from Watched to the Movies library")

        showsTab.tap()
        let continueWatching = app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
        XCTAssertTrue(continueWatching.waitForExistence(timeout: 5))
        continueWatching.tap()
        XCTAssertTrue(app.staticTexts["S1 E2 • Second Look"].waitForExistence(timeout: 5))
        if #available(iOS 27.0, *) {
            let close = app.buttons["episode-detail-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
        } else {
            leadingEdge.press(forDuration: 0.05, thenDragTo: swipeEnd)
        }
        XCTAssertTrue(continueWatching.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Coming Up"].exists)
        XCTAssertTrue(app.staticTexts["2 days"].exists)

        app.buttons["Continue Watching"].tap()
        XCTAssertTrue(app.staticTexts["UI Test Show"].waitForExistence(timeout: 5))

        searchTab.tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        XCTAssertTrue(searchField.isHittable)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    @MainActor
    func testWatchlistMovieMenuMarksWatched() {
        verifyWatchlistMovieMenu(accessibility: false)
    }

    @MainActor
    func testWatchlistMovieMenuAtAccessibilityTextSize() {
        verifyWatchlistMovieMenu(accessibility: true)
    }

    @MainActor
    private func verifyWatchlistMovieMenu(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments.append("UITEST_MODE")
        if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        app.launch()

        let movieTile = app.buttons["UI Test Movie"]
        XCTAssertTrue(movieTile.waitForExistence(timeout: 5))
        reveal(movieTile, in: app)
        movieTile.press(forDuration: 1)
        let markWatched = app.buttons["Mark as Watched"]
        XCTAssertTrue(markWatched.waitForExistence(timeout: 5))
        markWatched.tap()

        let emptyWatchlist = app.staticTexts["Nothing to watch"]
        XCTAssertTrue(emptyWatchlist.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSyncDiagnosticsAtStandardTextSize() throws {
        try verifySyncDiagnostics(contentSize: "UICTContentSizeCategoryL")
    }

    @MainActor
    func testSyncDiagnosticsAtAccessibilityTextSize() throws {
        try verifySyncDiagnostics(contentSize: "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge")
    }

    @MainActor
    private func verifySyncDiagnostics(contentSize: String) throws {
        let app = launchSyncSettings(contentSize: contentSize, state: "confirmation")
        XCTAssertFalse(app.buttons["settings-trakt-sync"].exists)
        XCTAssertFalse(app.buttons["Show Maintenance Tools"].exists)
        capture(app, "Simplified settings - " + contentSize)
        app.buttons["settings-sync"].tap()
        XCTAssertTrue(app.navigationBars["Library Sync"].waitForExistence(timeout: 5))
        let cloud = app.descendants(matching: .any)["icloud-sync-status"].firstMatch
        XCTAssertTrue(cloud.waitForExistence(timeout: 5))
        XCTAssertTrue(cloud.label.contains("Syncs Automatically"))
        capture(app, "Library sync overview - " + contentSize)
        revealTraktSection(in: app)
        XCTAssertFalse(app.buttons["Advanced"].exists)
        let traktStatus = app.descendants(matching: .any)["trakt-connection"]
        XCTAssertTrue(traktStatus.label.contains("4 of 10 pending changes need confirmation."))
        let pending = app.buttons["Review Pending Changes"]
        reveal(pending, in: app)
        let syncNow = app.buttons["Sync Now"]
        if !contentSize.contains("Accessibility") {
            XCTAssertGreaterThanOrEqual(syncNow.frame.height, 44)
            XCTAssertGreaterThanOrEqual(pending.frame.height, 44)
            XCTAssertLessThan(pending.frame.minY, syncNow.frame.minY)
        }
        capture(app, "Contextual Trakt issue - " + contentSize)
        pending.tap()
        XCTAssertTrue(app.navigationBars["Library Sync"].exists)
        let failed = app.buttons["Needs Attention (6)"]
        reveal(failed, in: app)
        let confirmation = app.buttons["Waiting for Confirmation (4)"]
        reveal(confirmation, in: app)
        capture(app, "Pending changes overview - " + contentSize)
        confirmation.tap()
        let episode = app.staticTexts["Example Show · S1 E1"]
        reveal(episode, in: app)
        capture(app, "Pending changes - " + contentSize)
        confirmation.tap()
        let move = app.buttons["Move Uploads to This Device"]
        reveal(move, in: app)
        move.tap()
        XCTAssertTrue(app.buttons["Move Pending Uploads"].waitForExistence(timeout: 5))
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.navigationBars["Library Sync"].tap()
        }
        let status = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == 'Trakt Service Status'")
        ).firstMatch
        reveal(status, in: app)
        let support = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == 'Contact Support'")
        ).firstMatch
        reveal(support, in: app)

        let erase = app.buttons["Erase All App Data"]
        XCTAssertFalse(erase.exists)
        let manage = app.buttons["Show Maintenance Tools"]
        reveal(manage, in: app)
        manage.tap()
        XCTAssertTrue(app.navigationBars["Library Sync"].exists)
        capture(app, "Library maintenance - " + contentSize)
        reveal(app.buttons["Check Library Data"], in: app)
        let rebuild = app.buttons["Rebuild from Trakt"]
        reveal(rebuild, in: app)
        rebuild.tap()
        XCTAssertTrue(app.buttons["Discard Changes and Rebuild"].waitForExistence(timeout: 5))
        capture(app, "Protected rebuild - " + contentSize)
        app.buttons["Cancel"].tap()
        reveal(erase, in: app)
        erase.tap()
        XCTAssertTrue(app.buttons["Erase All Data"].waitForExistence(timeout: 5))
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.navigationBars["Library Sync"].tap()
        }
        XCTAssertTrue(app.navigationBars["Library Sync"].exists)
    }

    @MainActor
    func testSupportAtStandardTextSize() throws { verifySupport(contentSize: "UICTContentSizeCategoryL") }

    @MainActor
    func testSupportAtAccessibilityTextSize() throws { verifySupport(contentSize: "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge") }

    @MainActor
    private func verifySupport(contentSize: String) {
        let app = launchSyncSettings(contentSize: contentSize, state: "normal")
        XCTAssertFalse(app.buttons["Contact Support"].exists)
        let about = app.buttons["settings-about"]
        reveal(about, in: app)
        XCTAssertTrue(app.buttons["Share iWatch"].exists)
        XCTAssertTrue(app.buttons["Rate iWatch"].exists)
        capture(app, "Settings app section - " + contentSize)
        about.tap()
        XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 5))
        let support = app.buttons["about-support"]
        reveal(support, in: app)
        capture(app, "About support - " + contentSize)
        support.tap()
        XCTAssertTrue(app.navigationBars["Contact Support"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Copy Catalog Details"].exists)
        let share = app.buttons["Share Diagnostic Report"]
        reveal(share, in: app)
        capture(app, "Support report - " + contentSize)
        app.navigationBars["Contact Support"].buttons.firstMatch.tap()
        XCTAssertFalse(app.buttons["Share iWatch"].exists)
        XCTAssertFalse(app.buttons["Rate iWatch"].exists)
        XCTAssertFalse(app.buttons["Acknowledgments"].exists)
        XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 5))
        reveal(app.descendants(matching: .any)["about-tmdb"].firstMatch, in: app)
        reveal(app.descendants(matching: .any)["about-trakt"].firstMatch, in: app)
        let attribution = app.staticTexts["iWatch is not endorsed or certified by TMDB or Trakt."]
        reveal(attribution, in: app)
        capture(app, "Inline provider credits - " + contentSize)
    }

    @MainActor
    private func revealTraktSection(in app: XCUIApplication) {
        let connection = app.descendants(matching: .any)["trakt-connection"]
        let connect = app.buttons["Connect Trakt"]
        let progress = app.descendants(matching: .any)["trakt-sync-progress"]
        if !app.navigationBars["Library Sync"].exists {
            let sync = app.buttons["settings-sync"]
            reveal(sync, in: app)
            sync.tap()
        }
        XCTAssertTrue(app.navigationBars["Library Sync"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings-trakt"].exists)
        for _ in 0..<15 {
            if [connection, connect, progress].contains(where: { $0.exists && $0.isHittable }) { return }
            app.swipeUp()
        }
        XCTFail("Expected inline Trakt connection or Connect control in Sync")
    }

    @MainActor
    func testTraktSetupCanStillDisconnect() throws {
        let app = launchSyncSettings(contentSize: "UICTContentSizeCategoryL", state: "setup")
        revealTraktSection(in: app)
        let resume = app.buttons["Resume Trakt Sync"]
        reveal(resume, in: app)
        XCTAssertFalse(app.buttons["Replace iWatch Library from Trakt"].exists)
        let disconnect = app.buttons["Disconnect Trakt"]
        reveal(disconnect, in: app)
        XCTAssertTrue(disconnect.waitForExistence(timeout: 5))
        XCTAssertTrue(disconnect.isEnabled)
        disconnect.tap()
        XCTAssertTrue(app.staticTexts["Disconnect Trakt?"].waitForExistence(timeout: 5))
        capture(app, "Trakt setup disconnect confirmation")
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.navigationBars["Library Sync"].tap()
        }
        XCTAssertTrue(app.navigationBars["Library Sync"].exists)
    }

    @MainActor
    func testTraktSetupAtAccessibilityTextSize() throws {
        let app = launchSyncSettings(contentSize: "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge", state: "setup")
        revealTraktSection(in: app)
        let resume = app.buttons["Resume Trakt Sync"]
        reveal(resume, in: app)
        XCTAssertTrue(resume.isEnabled)
        XCTAssertGreaterThanOrEqual(resume.frame.height, 44)
        resume.tap()
        XCTAssertTrue(app.buttons["Resume Sync"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '@example-watcher'")).firstMatch.exists)
        capture(app, "Trakt resume confirmation - accessibility")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Library Sync"].exists)
    }

    @MainActor
    func testTraktConnectedAtAccessibilityTextSize() throws {
        let app = launchSyncSettings(contentSize: "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge", state: "normal")
        revealTraktSection(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["trakt-connection"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["trakt-connection"].label.contains("Connected"))
        let sync = app.buttons["Sync Now"]
        reveal(sync, in: app)
        XCTAssertTrue(sync.isEnabled)
        XCTAssertGreaterThanOrEqual(sync.frame.height, 44)
        capture(app, "Connected Trakt - accessibility")
    }

    @MainActor
    func testSyncNormalOfflineAndSetupStates() throws {
        for state in ["normal", "offline", "syncing", "setup"] {
            let app = launchSyncSettings(contentSize: "UICTContentSizeCategoryL", state: state, theme: "2")
            revealTraktSection(in: app)
            XCTAssertTrue(app.navigationBars["Library Sync"].waitForExistence(timeout: 5))
            let cloud = app.descendants(matching: .any)["icloud-sync-status"].firstMatch
            let cloudTitle = ["normal": "Syncs Automatically", "offline": "iCloud Needs Attention",
                              "syncing": "Uploading Changes…", "setup": "Syncs Automatically"][state]!
            XCTAssertTrue(cloud.label.contains(cloudTitle))
            let expected = ["normal": "Trakt", "offline": "Connection Interrupted",
                            "syncing": "Syncing…", "setup": "Trakt Sync Paused"][state]!
            if state == "normal" {
                XCTAssertTrue(app.descendants(matching: .any)["trakt-connection"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.descendants(matching: .any)["trakt-connection"].label.contains("Connected"))
                XCTAssertTrue(app.buttons["Sync Now"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.staticTexts["Signed In to Trakt"].exists)
                XCTAssertFalse(app.staticTexts["Last Successful Sync"].exists)
            } else if state == "syncing" {
                reveal(app.descendants(matching: .any)["trakt-sync-progress"], in: app)
            } else if state != "setup" {
                let status = app.descendants(matching: .any)["trakt-connection"]
                reveal(status, in: app)
                XCTAssertTrue(status.label.contains(expected))
            }
            if state == "setup" {
                let resume = app.buttons["Resume Trakt Sync"]
                reveal(resume, in: app)
                XCTAssertTrue(resume.isEnabled)
                XCTAssertTrue(app.descendants(matching: .any)["trakt-connection"].label.contains("Trakt Sync Paused"))
                XCTAssertFalse(app.buttons["Replace iWatch Library from Trakt"].exists)
            }
            capture(app, "Trakt - " + state)
            app.terminate()
        }
    }

    @MainActor
    private func launchSyncSettings(
        contentSize: String, state: String, theme: String? = nil, additionalArguments: [String] = []
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_SYNC_STATE", state,
            "-appTheme", theme ?? (contentSize.contains("Accessibility") ? "2" : "1"),
            "-UIPreferredContentSizeCategoryName", contentSize] + additionalArguments
        if contentSize.contains("Accessibility") { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        // A cold launch can expose the toolbar accessibility element before
        // it has a valid hit point. Do not tap until it is actually hittable.
        guard settings.wait(for: \.isHittable, toEqual: true, timeout: 15) else {
            capture(app, "Settings toolbar not hittable - " + state)
            XCTFail("Expected a hittable Settings toolbar button")
            return app
        }
        settings.tap()
        // Verify the real destination before scrolling or asserting sync state.
        // A missed tap is a failure, not a reason to retry the navigation.
        let reachedSettings = app.navigationBars["Settings"].waitForExistence(timeout: 10)
        if !reachedSettings { capture(app, "Settings destination not reached - " + state) }
        XCTAssertTrue(reachedSettings, "Expected Settings after tapping the toolbar button")
        return app
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<15 {
            if element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable, "Expected reachable element: " + element.description)
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testGuestAccountAtStandardAndAccessibilityTextSizes() {
        for contentSize in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"] {
            let app = launchSyncSettings(contentSize: contentSize, state: "normal",
                                         additionalArguments: ["UITEST_ACCOUNT_SIGN_IN"])
            let account = app.buttons["settings-account"]
            XCTAssertTrue(account.waitForExistence(timeout: 5))
            XCTAssertTrue(account.isHittable)
            XCTAssertTrue(account.label.contains("Guest"))
            XCTAssertTrue(account.label.contains("Account"))
            let sync = app.buttons["settings-sync"]
            XCTAssertTrue(sync.isHittable)
            XCTAssertLessThan(account.frame.minY, sync.frame.minY)
            capture(app, "Settings account row - " + contentSize)
            account.tap()

            let accountBar = app.navigationBars["Account"]
            XCTAssertTrue(accountBar.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Guest"].isHittable)
            XCTAssertTrue(app.staticTexts["You can use iWatch without an account."].isHittable)

            let signIn = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Sign in with Apple")).firstMatch
            XCTAssertTrue(signIn.isHittable)
            XCTAssertFalse(accountBar.buttons["Edit"].exists)
            capture(app, "Guest account - " + contentSize)
            accountBar.buttons.firstMatch.tap()
            XCTAssertTrue(account.isHittable)
            app.terminate()
        }
    }

    @MainActor
    func testSignedInAccountEditingAtStandardAndAccessibilityTextSizes() {
        for contentSize in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"] {
            let app = XCUIApplication()
            app.launchArguments += ["UITEST_MODE", "UITEST_ACCOUNT_PROFILE", "-appTheme", "2",
                                    "-UIPreferredContentSizeCategoryName", contentSize]
            if contentSize.contains("Accessibility") { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
            app.launch()
            let settings = app.buttons["Settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.tap()
            app.buttons["settings-account"].tap()

            let accountBar = app.navigationBars["Account"]
            XCTAssertTrue(accountBar.waitForExistence(timeout: 5))
            let username = app.textFields["Display Name"]
            XCTAssertFalse(username.exists)
            XCTAssertTrue(app.buttons["Sign Out"].exists)
            // Watch History adds a row, so the Form may lazily expose this action below the fold.
            let deleteAccount = app.buttons["Delete Account"]
            reveal(deleteAccount, in: app)
            XCTAssertTrue(deleteAccount.isHittable)
            capture(app, "Signed-in account - " + contentSize)
            accountBar.buttons["Edit"].tap()

            let editBar = app.navigationBars["Edit Account"]
            XCTAssertTrue(editBar.waitForExistence(timeout: 5))
            XCTAssertEqual(username.value as? String, "Sample Viewer")
            XCTAssertFalse(app.buttons["Save"].isEnabled)
            XCTAssertFalse(app.buttons["Sign Out"].exists)
            XCTAssertFalse(app.buttons["Delete Account"].exists)
            capture(app, "Edit account - " + contentSize)

            username.tap()
            username.typeText(" Updated")
            XCTAssertTrue(app.buttons["Save"].isEnabled)
            editBar.buttons["Cancel"].tap()
            XCTAssertTrue(accountBar.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Sample Viewer"].exists)

            accountBar.buttons["Edit"].tap()
            XCTAssertEqual(username.value as? String, "Sample Viewer")
            app.terminate()
        }
    }

    @MainActor
    func testLaunchTabsTransitionLabSettingsApplyAcrossRealRoutes() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_TRANSITION_LAB", "UITEST_PROVIDER_HEADER"]
        app.launch()

        func openLab() {
            let settings = app.buttons["Settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.tap()
            let lab = app.buttons["Transition Lab"]
            for _ in 0..<5 {
                if lab.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(lab.isHittable)
            lab.tap()
        }
        func choose(_ style: String) {
            let navigation = app.buttons["transition-lab-navigation"]
            XCTAssertTrue(navigation.waitForExistence(timeout: 5))
            navigation.tap()
            app.buttons[style].tap()
        }
        func back(to title: String) {
            tapNativeBack(in: app, to: title)
        }
        func exitLab() {
            back(to: "Settings")
            let close = app.buttons["Close Settings"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
        }

        openLab()
        XCTAssertFalse(app.staticTexts["Try It"].exists)
        XCTAssertFalse(app.buttons["transition-lab-sample-poster"].exists)
        let slide = app.switches["transition-lab-slide"]
        XCTAssertTrue(slide.isEnabled)
        XCTAssertEqual(slide.value as? String, "1", "A fresh UI fixture must start with the default artwork slide")
        setSettingsSwitch(slide, on: true)
        setSettingsSwitch(slide, on: false)
        choose("Zoom")
        XCTAssertFalse(app.switches["transition-lab-slide"].isEnabled)
        exitLab()
        let movie = app.buttons["UI Test Movie"]
        XCTAssertTrue(movie.waitForExistence(timeout: 5))
        movie.tap()
        let movieDetail = app.buttons["Viewing status: Watchlist"]
        XCTAssertTrue(movieDetail.waitForExistence(timeout: 5))
        back(to: "Movies")
        XCTAssertTrue(movie.waitForExistence(timeout: 5))
        XCTAssertTrue(movieDetail.waitForNonExistence(timeout: 5))

        movie.tap()
        XCTAssertTrue(movieDetail.waitForExistence(timeout: 5))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.55))
        let short = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.55))
        edge.press(forDuration: 0.04, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(movieDetail.waitForExistence(timeout: 5))
        let across = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.55))
        edge.press(forDuration: 0.04, thenDragTo: across, withVelocity: .fast, thenHoldForDuration: 0.05)
        XCTAssertTrue(movieDetail.waitForNonExistence(timeout: 5))
        XCTAssertTrue(movie.waitForExistence(timeout: 5))

        openLab()
        XCTAssertTrue(app.buttons["transition-lab-navigation"].label.contains("Zoom")
                      || (app.buttons["transition-lab-navigation"].value as? String) == "Zoom")
        choose("Crossfade")
        XCTAssertFalse(app.switches["transition-lab-slide"].isEnabled)
        exitLab()

        app.tabBars.buttons["Search"].tap()
        let service = app.buttons["Fixture Service"]
        XCTAssertTrue(service.waitForExistence(timeout: 5))
        service.tap()
        let providerHeader = app.staticTexts["provider-header-name"]
        XCTAssertTrue(providerHeader.waitForExistence(timeout: 5))
        back(to: "Search")
        XCTAssertTrue(service.waitForExistence(timeout: 5))
        XCTAssertTrue(providerHeader.waitForNonExistence(timeout: 5))

        openLab()
        choose("Automatic")
        XCTAssertTrue(slide.isEnabled)
        XCTAssertEqual(slide.value as? String, "0")
        setSettingsSwitch(slide, on: true)
        exitLab()

        app.tabBars.buttons["Shows"].tap()
        let banner = app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        banner.tap()
        let markWatched = app.buttons["Mark Watched"]
        XCTAssertTrue(markWatched.waitForExistence(timeout: 5))
        // Restoring Automatic should restore the normal presentation, too.
        if #available(iOS 27.0, *) {
            let close = app.buttons["episode-detail-close"]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            XCTAssertTrue(close.isHittable && close.isEnabled)
            close.tap()
        } else {
            back(to: "Shows")
        }
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertTrue(markWatched.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testSettingsNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments.append("UITEST_MODE")
        app.launch()

        let settingsButton = app.buttons["Settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5))
        settingsButton.tap()

        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Preferences"].exists)
        XCTAssertTrue(app.buttons["settings-sync"].exists)

        revealTraktSection(in: app)
        XCTAssertTrue(app.navigationBars["Library Sync"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Connect Trakt"].exists)
        capture(app, "Disconnected Trakt")

        app.navigationBars["Library Sync"].buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Appearance,'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["System"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Light"].exists)
        XCTAssertTrue(app.buttons["Dark"].exists)
    }

    @MainActor
    func testStartPageDoesNotFollowOrSwitchTheActiveTab() throws {
        let app = launchSyncSettings(contentSize: "UICTContentSizeCategoryL", state: "normal")
        let startPage = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Start Page,'")).firstMatch
        startPage.tap()
        app.collectionViews.buttons["Search"].tap()
        app.buttons["Close Settings"].tap()
        XCTAssertTrue(app.navigationBars["Movies"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Shows"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Start Page,' AND label CONTAINS 'Search'")).firstMatch.exists)
    }

    @MainActor
    func testNotificationSettingsAtStandardTextSize() throws {
        verifyNotificationSettings(contentSize: "UICTContentSizeCategoryL")
    }

    @MainActor
    func testNotificationSettingsOffersHourlyAndCustomTiming() {
        verifyNotificationTimingMenu(contentSize: "UICTContentSizeCategoryL")
    }

    @MainActor
    func testNotificationTimingMenuAtAccessibilityTextSize() {
        verifyNotificationTimingMenu(contentSize: "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge")
    }

    @MainActor
    private func verifyNotificationTimingMenu(contentSize: String) {
        let app = launchSyncSettings(contentSize: contentSize, state: "normal",
            additionalArguments: ["-releaseNotifications.episodesEnabled", "YES"])
        let notifications = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Notifications'")).firstMatch
        reveal(notifications, in: app)
        notifications.tap()
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 5))

        let timing = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Notify Me'")).firstMatch
        reveal(timing, in: app)
        timing.tap()
        let hourly = app.buttons["1 Hour Before"]
        XCTAssertTrue(hourly.waitForExistence(timeout: 5))
        XCTAssertTrue(hourly.isHittable)
        let custom = app.buttons["Custom"]
        XCTAssertTrue(custom.waitForExistence(timeout: 5))
        XCTAssertTrue(custom.isHittable)
        custom.tap()

        // Choosing from the menu must not push a separate settings screen.
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 5))
        let amount = app.textFields.matching(
            NSPredicate(format: "label CONTAINS %@", "Custom reminder amount")
        ).firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        reveal(amount, in: app)
        XCTAssertTrue(amount.isHittable)
        let unit = app.buttons.matching(NSPredicate(
            format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR value CONTAINS[c] %@", "Unit", "minutes", "minutes"
        )).firstMatch
        reveal(unit, in: app)
        XCTAssertTrue(unit.isHittable)
        unit.tap()
        let hours = app.buttons["hours"]
        XCTAssertTrue(hours.waitForExistence(timeout: 5))
        hours.tap()
        XCTAssertTrue(app.navigationBars["Notifications"].exists)
        XCTAssertTrue(amount.exists)
    }

    @MainActor
    func testScheduledRemindersOpensReadOnlyList() {
        let app = launchSyncSettings(contentSize: "UICTContentSizeCategoryL", state: "normal",
            additionalArguments: ["-releaseNotifications.episodesEnabled", "YES"])
        let notifications = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Notifications'")).firstMatch
        reveal(notifications, in: app)
        notifications.tap()
        let scheduled = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Scheduled Reminders'")).firstMatch
        reveal(scheduled, in: app)
        XCTAssertTrue(scheduled.isHittable)
        scheduled.tap()
        XCTAssertTrue(app.navigationBars["Scheduled Reminders"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No Scheduled Reminders"].exists || app.staticTexts["Alert Time"].exists)
    }

    @MainActor
    func testNotificationSettingsAtAccessibilityTextSize() throws {
        verifyNotificationSettings(contentSize: "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge")
    }

    @MainActor
    private func verifyNotificationSettings(contentSize: String) {
        let app = launchSyncSettings(contentSize: contentSize, state: "normal",
            additionalArguments: ["-releaseNotifications.episodesEnabled", "YES"])
        let notifications = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Notifications'")).firstMatch
        reveal(notifications, in: app)
        notifications.tap()
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["Release Notifications"].exists)
        for title in ["TV Episodes", "Movies"] {
            let toggle = app.switches[title]
            reveal(toggle, in: app)
            XCTAssertTrue(toggle.exists)
            XCTAssertTrue(toggle.isEnabled)
        }
        XCTAssertFalse(app.buttons["Allow Notifications"].exists)
        capture(app, "Notification preferences - " + contentSize)
        let timing = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Notify Me'")).firstMatch
        reveal(timing, in: app)
        capture(app, "Notification timing - " + contentSize)
    }

    @MainActor
    func testTraktConnectAtAccessibilityTextSize() throws {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_ACCESSIBILITY_TEXT", "-appTheme", "2",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        revealTraktSection(in: app)
        let connect = app.buttons["Connect Trakt"]
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        reveal(connect, in: app)
        XCTAssertTrue(connect.isHittable)
        XCTAssertGreaterThanOrEqual(connect.frame.height, 44)
        capture(app, "Disconnected Trakt - accessibility")
    }

    @MainActor
    func testRetainedLibraryErrorStandard() throws { verifyRetainedLibraryError(accessibility: false) }

    @MainActor
    func testRetainedLibraryErrorAccessibility() throws { verifyRetainedLibraryError(accessibility: true) }

    @MainActor
    private func verifyRetainedLibraryError(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_RETAINED_LIBRARY_ERROR", "-appTheme", accessibility ? "2" : "1"]
        if accessibility {
            app.launchArguments += ["UITEST_ACCESSIBILITY_TEXT", "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
        }
        app.launch()
        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        capture(app, "Retained library - \(accessibility ? "accessibility" : "standard")")
        retry.tap()
        let movie = app.buttons["UI Test Movie"]
        reveal(movie, in: app)
        XCTAssertTrue(movie.exists)
        XCTAssertFalse(app.staticTexts["Unable to Load Movies"].exists)
    }

    @MainActor
    func testReferenceGalleryStandard() throws { verifyReferenceGallery(accessibility: false) }

    @MainActor
    func testReferenceGalleryAccessibility() throws { verifyReferenceGallery(accessibility: true) }

    @MainActor
    private func verifyReferenceGallery(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "-appTheme", accessibility ? "2" : "1"]
        if accessibility {
            app.launchArguments += ["UITEST_ACCESSIBILITY_TEXT", "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
        }
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let gallery = app.buttons["Reference Gallery"]
        reveal(gallery, in: app)
        gallery.tap()
        XCTAssertTrue(app.navigationBars["Reference Gallery"].waitForExistence(timeout: 5))
        let offline = app.buttons["Offline Library"]
        reveal(offline, in: app)
        offline.tap()
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 5))
        capture(app, "Gallery offline library - \(accessibility)")
        app.navigationBars["Movies"].buttons.firstMatch.tap()
        let notifications = app.buttons["Notifications — Blocked"]
        reveal(notifications, in: app)
        notifications.tap()
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 5))
        capture(app, "Notification access - \(accessibility)")
        XCTAssertFalse(app.buttons["Notification Settings"].isEnabled)
    }

    @MainActor
    func testLibraryStartupRecoveryStandard() throws { verifyStartupRecovery(accessibility: false) }

    @MainActor
    func testLibraryStartupRecoveryAccessibility() throws { verifyStartupRecovery(accessibility: true) }

    @MainActor
    private func verifyStartupRecovery(accessibility: Bool) {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_STORE_OPEN_FAILURE", "-appTheme", accessibility ? "2" : "1"]
        if accessibility {
            app.launchArguments += ["UITEST_ACCESSIBILITY_TEXT", "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
        }
        app.launch()
        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        XCTAssertFalse(app.tabBars.buttons["Movies"].exists)
        XCTAssertFalse(app.buttons["Reset"].exists)
        capture(app, "Library startup recovery - \(accessibility)")
        reveal(retry, in: app)
        retry.tap()
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.tabBars.buttons["Movies"].exists)
    }

    @MainActor
    func testAboutLightStandard() throws {
        try verifyAbout(theme: "light", accessibility: false)
    }

    @MainActor
    func testAboutDarkStandard() throws {
        try verifyAbout(theme: "dark", accessibility: false)
    }

    @MainActor
    func testAboutLightAccessibility() throws {
        try verifyAbout(theme: "light", accessibility: true)
    }

    @MainActor
    func testAboutDarkAccessibility() throws {
        try verifyAbout(theme: "dark", accessibility: true)
    }

    @MainActor
    func testAboutLandscapeStandard() throws {
        try verifyAbout(theme: "dark", accessibility: false, landscape: true)
    }

    @MainActor
    private func verifyAbout(theme: String, accessibility: Bool, landscape: Bool = false) throws {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "-appTheme", theme == "dark" ? "2" : "1"]
        if accessibility {
            app.launchArguments += ["UITEST_ACCESSIBILITY_TEXT",
                "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
        }
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let about = app.buttons["About"]
        for _ in 0..<6 {
            if about.isHittable { break }
            app.collectionViews.firstMatch.swipeUp()
        }
        if landscape { capture(app, "Landscape settings") }
        XCTAssertTrue(about.isHittable)
        about.tap()
        XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 5))
        if !accessibility && !landscape {
            app.descendants(matching: .any)["about-app-identity"].firstMatch.press(forDuration: 1)
            let copyVersion = app.buttons["Copy Version"]
            XCTAssertTrue(copyVersion.waitForExistence(timeout: 3))
            copyVersion.tap()
        }

        if !accessibility && !landscape {
            for identifier in ["about-tmdb", "about-trakt"] {
                let link = app.descendants(matching: .any)[identifier].firstMatch
                XCTAssertTrue(link.isHittable, "Integration must be visible before scrolling")
                XCTAssertTrue(app.frame.contains(link.frame))
            }
        }
        let identity = XCTAttachment(screenshot: app.screenshot())
        identity.name = "About identity - \(theme) - \(accessibility ? "accessibility" : "standard")"
        identity.lifetime = .keepAlways
        add(identity)

        func revealAbout(_ element: XCUIElement) {
            for _ in 0..<15 {
                if element.isHittable { return }
                app.collectionViews.firstMatch.swipeUp()
            }
            XCTAssertTrue(element.isHittable, "Expected reachable About element: " + element.description)
        }

        revealAbout(app.buttons["about-support"])
        XCTAssertLessThanOrEqual(app.buttons["about-support"].frame.width, 600)
        XCTAssertFalse(app.buttons["Share iWatch"].exists)
        XCTAssertFalse(app.buttons["Rate iWatch"].exists)
        revealAbout(app.descendants(matching: .any)["about-privacy"].firstMatch)
        XCTAssertFalse(app.buttons["Acknowledgments"].exists)
        for identifier in ["about-tmdb", "about-trakt"] {
            let link = app.descendants(matching: .any)[identifier].firstMatch
            revealAbout(link)
            if !landscape {
                let frame = link.frame
                // Accessibility frames are converted between coordinate spaces and can round below 44 by a few ULPs.
                let frameRoundingTolerance: CGFloat = 0.000_001
                XCTAssertGreaterThanOrEqual(frame.width + frameRoundingTolerance, 44)
                XCTAssertGreaterThanOrEqual(frame.height + frameRoundingTolerance, 44)
            }
        }
        let links = XCTAttachment(screenshot: app.screenshot())
        links.name = "About links - \(theme) - \(accessibility ? "accessibility" : "standard")"
        links.lifetime = .keepAlways
        add(links)
    }

}
