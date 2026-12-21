import XCTest

final class FriendsUITests: XCTestCase {
    @MainActor
    func testPendingRequestHasNoHistoryUntilAcceptance() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.launch()
        showAccount(app)
        app.buttons["account-friends"].tap()
        XCTAssertTrue(app.buttons["Accept"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.navigationBars["Recent Watch History"].exists)
        app.buttons["Accept"].tap()
        let confirmation = app.alerts.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "existing and future recent watches")).firstMatch.exists)
        confirmation.buttons["Accept"].tap()
        let friend = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Violet Viewer")).firstMatch
        XCTAssertTrue(friend.waitForExistence(timeout: 8))
        friend.tap()
        XCTAssertTrue(app.navigationBars["Recent Watch History"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Recent Watches"].waitForExistence(timeout: 8))
        app.buttons["Friend Options"].tap()
        app.buttons["Remove Friend"].tap()
        let removal = app.alerts.firstMatch
        XCTAssertTrue(removal.waitForExistence(timeout: 5))
        removal.buttons["Remove Friend"].tap()
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 8))
        XCTAssertFalse(friend.exists)
    }

    @MainActor
    func testInviteOpensPreviewWithoutSendingARequest() throws {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.open(try XCTUnwrap(URL(string: "iwatch-friends://invite/da487fefb426479492021d8a13ddcabc")))
        XCTAssertTrue(app.navigationBars["Add Friend"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Violet Viewer"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Send Request"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor
    func testCardLinkUsesTheSameRequestPreviewAndDoesNotAddAFriend() throws {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.open(try XCTUnwrap(URL(string: "iwatch-friends://card/60800f5dcc454d9db879ee57ba78e032")))
        XCTAssertTrue(app.navigationBars["Add Friend"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Violet Viewer"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Send Request"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor
    func testMyWatchHistoryDoesNotRequireAnAccount() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE"]
        app.launch()
        showAccount(app)
        XCTAssertFalse(app.buttons["account-friends"].exists)
        XCTAssertFalse(app.staticTexts["account-current-username"].exists)
        app.buttons["account-watch-history"].tap()
        XCTAssertTrue(app.navigationBars["My Watch History"].waitForExistence(timeout: 8))
        let history = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["Recent Watches", "Nothing Watched Yet"])).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 8))
    }

    @MainActor
    func testPersonalHistoryEpisodeInRailAndGrid() {
        for accessibility in [false, true] {
            let app = XCUIApplication()
            app.launchArguments += ["UITEST_MODE", "UITEST_SEEDED_EPISODE_DETAILS"]
            if accessibility { app.launchArguments.append("UITEST_ACCESSIBILITY_TEXT") }
            app.launch()
            showAccount(app)
            let history = app.buttons["account-watch-history"]
            if !history.isHittable { app.swipeUp() }
            history.tap()
            XCTAssertTrue(app.staticTexts["Recent Watches"].waitForExistence(timeout: 8))
            for location in ["recent", "dated"] {
                let episode = app.descendants(matching: .any).matching(NSPredicate(
                    format: "identifier == %@ AND label CONTAINS %@ AND label CONTAINS %@",
                    "history-" + location, "Season 1, Episode 1", "Pilot"
                )).firstMatch
                if !episode.waitForExistence(timeout: 5) { app.swipeUp() }
                XCTAssertTrue(episode.waitForExistence(timeout: 8))
                XCTAssertGreaterThanOrEqual(episode.frame.minX, app.frame.minX)
                XCTAssertLessThanOrEqual(episode.frame.maxX, app.frame.maxX)
            }
            app.terminate()
        }
    }

    @MainActor
    func testMyCardUsesAccountProfileAndOffersShare() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.launch()
        showAccount(app)
        let card = app.buttons["friends-ticket"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.tap()
        XCTAssertTrue(app.navigationBars["My iWatch Card"].waitForExistence(timeout: 8))
        let renderedName = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Sample Viewer")).firstMatch
        XCTAssertTrue(renderedName.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Share Card"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testAccountShowsSavedFriendsUsername() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.launch()
        showAccount(app)
        let handle = app.staticTexts["account-current-username"]
        XCTAssertTrue(handle.waitForExistence(timeout: 8))
        XCTAssertEqual(handle.label, "@sample_viewer")
        app.navigationBars["Account"].buttons["Edit"].tap()
        let field = app.textFields["account-friends-username"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        if !field.isHittable { app.swipeUp() }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        field.typeText("2")
        app.navigationBars["Edit Account"].buttons["Save"].tap()
        XCTAssertTrue(handle.waitForExistence(timeout: 8))
        XCTAssertEqual(handle.label, "@sample_viewer2")
    }

    @MainActor
    func testUsernameLivesInAccountEditAndLookupUsesConsentPreview() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.launch()
        showAccount(app)
        XCTAssertTrue(app.buttons["friends-ticket"].waitForExistence(timeout: 8))
        app.navigationBars["Account"].buttons["Edit"].tap()
        let edit = app.textFields["account-friends-username"]
        if !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(edit.exists)
        app.navigationBars.buttons["Cancel"].tap()
        app.buttons["account-friends"].tap()
        let add = app.buttons["friends-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["friends-ticket"].exists)
        add.tap()
        let lookup = app.textFields["friends-lookup-handle"]
        XCTAssertTrue(lookup.waitForExistence(timeout: 8))
        lookup.tap()
        lookup.typeText("arc_friend")
        XCTAssertFalse(app.buttons["Send Request"].exists)
        app.buttons["Find Username"].tap()
        XCTAssertTrue(app.staticTexts["Arc Friend"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Send Request"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor
    func testScannerPasteRoutesToPreviewWithoutCreatingFriendship() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.launch()
        showAccount(app)
        app.buttons["account-friends"].tap()
        let add = app.buttons["friends-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        app.buttons["friends-scan-card"].tap()
        let paste = app.textFields["Paste iWatch link"]
        XCTAssertTrue(paste.waitForExistence(timeout: 8))
        paste.tap()
        paste.typeText("https://tylerkeegan.com/iwatch/friends/card/60800f5dcc454d9db879ee57ba78e032")
        let openLink = app.buttons["Open Link"]
        if !openLink.isHittable { app.swipeUp() }
        XCTAssertTrue(openLink.isHittable)
        openLink.tap()
        XCTAssertTrue(app.navigationBars["Add Friend"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Violet Viewer"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Send Request"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor
    private func showAccount(_ app: XCUIApplication) {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let account = app.buttons["settings-account"]
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
    }
}
