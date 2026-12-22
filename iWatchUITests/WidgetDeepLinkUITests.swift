import XCTest

final class WidgetDeepLinkUITests: XCTestCase {
    @MainActor
    func testContinueWatchingWidgetOpensExactEpisodeAndClosesToShows() throws {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE", "UITEST_SEEDED_EPISODE_DETAILS"]
        let url = try XCTUnwrap(URL(string: "iwatch-widget://library/episode?show=202&season=1&episode=2&tmdb=302"))
        app.open(url)

        XCTAssertTrue(app.staticTexts["S1 E2 • Second Look"].waitForExistence(timeout: 15))
        let close = app.buttons["episode-detail-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(app.buttons["UI Test Show, Season 1 Episode 2, Continue Watching"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testEpisodeDetailMatchedEnglishDubCanRevealOriginalDate() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "UITEST_MODE", "UITEST_SEEDED_EPISODE_DETAILS", "UITEST_ENGLISH_DUB_SCHEDULE",
            "-preferEnglishDubs", "YES"
        ]
        let url = try XCTUnwrap(URL(string: "iwatch-widget://library/episode?show=202&season=1&episode=2&tmdb=302"))
        app.open(url)

        XCTAssertTrue(app.staticTexts["S1 E2 • Second Look"].waitForExistence(timeout: 15))
        let expectedDub = app.buttons["episode-dub-expected"]
        XCTAssertTrue(expectedDub.waitForExistence(timeout: 8))
        XCTAssertTrue(expectedDub.label.contains("English dub expected"))
        expectedDub.tap()
        XCTAssertTrue(app.staticTexts["Original Air Date"].waitForExistence(timeout: 5))
    }
}
