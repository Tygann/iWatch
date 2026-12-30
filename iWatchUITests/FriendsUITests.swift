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
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_FRIENDS_EMPTY", "UITEST_FRIENDS_DELAY_REFRESH"]
        app.open(try XCTUnwrap(URL(string: "iwatch-friends://invite/da487fefb426479492021d8a13ddcabc")))
        XCTAssertTrue(app.navigationBars["Add Friend"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Violet Viewer"].waitForExistence(timeout: 8))
        let send = app.buttons["friends-preview-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        XCTAssertTrue(send.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(send.isEnabled)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        send.tap()
        let consent = app.alerts["Send Friend Request?"]
        XCTAssertTrue(consent.waitForExistence(timeout: 8))
        consent.buttons["Cancel"].tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        app.navigationBars["Add Friend"].buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["No Friends Yet"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Cancel"].exists)
    }

    @MainActor
    func testCardLinkUsesTheSameRequestPreviewAndDoesNotAddAFriend() throws {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.open(try XCTUnwrap(URL(string: "iwatch-friends://card/60800f5dcc454d9db879ee57ba78e032")))
        XCTAssertTrue(app.navigationBars["Add Friend"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Violet Viewer"].waitForExistence(timeout: 8))
        let send = app.buttons["friends-preview-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        XCTAssertTrue(send.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(send.isEnabled)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        send.tap()
        let consent = app.alerts["Send Friend Request?"]
        XCTAssertTrue(consent.waitForExistence(timeout: 8))
        consent.buttons["Cancel"].tap()
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        app.navigationBars["Add Friend"].buttons["Close"].tap()
        let add = app.buttons["friends-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Send Request"].exists)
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
        XCTAssertTrue(card.wait(for: \.isEnabled, toEqual: true, timeout: 8))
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
        XCTAssertTrue(app.buttons["friends-ticket"].wait(for: \.isEnabled, toEqual: true, timeout: 8))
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
        let lookup = app.searchFields.firstMatch
        XCTAssertTrue(lookup.waitForExistence(timeout: 8))
        lookup.tap()
        lookup.typeText("arc_friend")
        XCTAssertFalse(app.buttons["Send Request"].exists)
        lookup.typeText("\n")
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
    func testFriendsInitialLoadFailureIsNotAnEmptyListAndCanRecover() throws {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_FRIENDS_COLD_LOAD_ERROR"]
        app.open(try XCTUnwrap(URL(string: "iwatch-friends://invite/da487fefb426479492021d8a13ddcabc")))
        XCTAssertTrue(app.descendants(matching: .any)["friends-loading"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["friends-empty-add"].exists)
        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["friends-empty-add"].exists)
        XCTAssertFalse(app.buttons["Accept"].exists)
        retry.tap()
        XCTAssertTrue(app.navigationBars["Add Friend"].waitForExistence(timeout: 10))
        let send = app.buttons["friends-preview-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        XCTAssertTrue(send.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(retry.exists)
        app.navigationBars["Add Friend"].buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Accept"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["friends-add"].exists)
    }

    @MainActor
    func testWarmFriendsRefreshFailureDoesNotFlashLoadingOrExposeUnverifiedRows() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_FRIENDS_LOAD_ERROR"]
        app.launch()
        showAccount(app)
        XCTAssertTrue(app.staticTexts["account-current-username"].waitForExistence(timeout: 8))
        app.buttons["account-friends"].tap()
        XCTAssertTrue(app.buttons["Accept"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any)["friends-loading"].exists)
        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["Accept"].exists)
        XCTAssertFalse(app.buttons["friends-empty-add"].exists)
        retry.tap()
        XCTAssertTrue(app.buttons["Accept"].waitForExistence(timeout: 8))
        XCTAssertFalse(retry.exists)
    }

    @MainActor
    func testColdAccountPresentationRetainsSlotsAndOnlyRestoresMatchingOwner() {
        let app = XCUIApplication()
        let args = ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_FRIENDS_EMPTY",
                    "UITEST_ACCOUNT_COLD_PRESENTATION", "UITEST_ACCOUNT_DELAY_PROFILE"]
        app.launchArguments = args + ["UITEST_ACCOUNT_CLEAR_PRESENTATION"]
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let profileRow = app.buttons["settings-account"]
        XCTAssertTrue(profileRow.waitForExistence(timeout: 5))
        let firstProfileRow = profileRow.frame
        profileRow.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
        let username = app.staticTexts["account-current-username"]
        let friends = app.buttons["account-friends"]
        let card = app.buttons["friends-ticket"]
        XCTAssertTrue(friends.exists)
        XCTAssertTrue(card.exists, "Reserve the Card row even while identity is unknown")
        XCTAssertFalse(card.isEnabled, "A cold cached/placeholder card is never authorization")
        XCTAssertFalse(username.exists, "A genuinely unknown first-run handle must not be fabricated")
        let firstFriends = friends.frame
        let firstCard = card.frame
        XCTAssertTrue(username.waitForExistence(timeout: 30))
        XCTAssertTrue(card.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertEqual(friends.frame.minY, firstFriends.minY, accuracy: 2)
        XCTAssertEqual(card.frame.minY, firstCard.minY, accuracy: 2)
        let confirmedUsername = username.frame
        let settingsBack = app.navigationBars["Account"].buttons["BackButton"]
        let railBack = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled }
        if settingsBack.exists && settingsBack.isHittable { settingsBack.tap() }
        else if let railBack { railBack.tap() }
        else { XCTFail("No actionable native Account back control"); return }
        XCTAssertTrue(profileRow.waitForExistence(timeout: 5))
        XCTAssertTrue(profileRow.label.contains("Sample Viewer"))
        XCTAssertEqual(profileRow.frame.height, firstProfileRow.height, accuracy: 2)
        XCTAssertEqual(profileRow.frame.minY, firstProfileRow.minY, accuracy: 2)
        app.terminate()

        app.launchArguments = args
        app.launch()
        showAccount(app)
        XCTAssertTrue(username.exists, "Confirmed same-owner username survives a hard relaunch")
        XCTAssertEqual(username.label, "@sample_viewer")
        XCTAssertEqual(username.frame.minY, confirmedUsername.minY, accuracy: 2)
        XCTAssertEqual(friends.frame.minY, firstFriends.minY, accuracy: 2)
        XCTAssertEqual(card.frame.minY, firstCard.minY, accuracy: 2)
        XCTAssertFalse(card.isEnabled, "Cached identity alone must never authorize Card access")
        XCTAssertTrue(card.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        app.terminate()

        app.launchArguments = args + ["UITEST_ACCOUNT_OTHER_OWNER"]
        app.launch()
        showAccount(app)
        XCTAssertFalse(username.exists, "Never restore the prior owner's identity")
        XCTAssertFalse(card.isEnabled)
        XCTAssertTrue(username.waitForExistence(timeout: 30))
        XCTAssertEqual(username.label, "@other_viewer")
        XCTAssertTrue(card.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    }

    @MainActor
    func testWarmFriendsRefreshKeepsNativeActionsEnabledAndInPlace() {
        let app = XCUIApplication()
        app.launchArguments = ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_FRIENDS_EMPTY",
                               "UITEST_FRIENDS_SLOW_NAV_REFRESH"]
        app.launch()
        showAccount(app)
        XCTAssertTrue(app.staticTexts["account-current-username"].waitForExistence(timeout: 8))
        let friends = app.buttons["account-friends"]
        let empty = app.buttons["friends-empty-add"]
        let toolbar = app.buttons["friends-add"]
        var emptyFrame: CGRect?
        for entry in 0..<2 {
            friends.tap()
            XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 5))
            XCTAssertTrue(empty.waitForExistence(timeout: 2))
            XCTAssertTrue(toolbar.exists)
            XCTAssertTrue(empty.isEnabled)
            XCTAssertTrue(toolbar.isEnabled)
            XCTAssertFalse(app.descendants(matching: .any)["friends-loading"].exists)
            XCTAssertEqual(toolbar.value as? String ?? "", "")
            if let emptyFrame { XCTAssertEqual(empty.frame.minY, emptyFrame.minY, accuracy: 2) }
            else { emptyFrame = empty.frame }
            // The fixture keeps the same-owner refresh pending through the
            // complete native push; the controls must not flicker mid-refresh.
            if entry == 0 {
                empty.tap()
                XCTAssertTrue(app.navigationBars["Add Friend"].waitForExistence(timeout: 5))
                app.navigationBars["Add Friend"].buttons["Close"].tap()
                XCTAssertTrue(empty.waitForExistence(timeout: 5))
            }
            let back = app.navigationBars["Friends"].buttons["BackButton"]
            let railBack = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled }
            // An ordinary native nav-bar back has the leading-edge swipe.
            // Duo's trailing rail uses its own native actionable Back control.
            if entry == 1 && back.exists && back.isHittable {
                let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
                edge.press(forDuration: 0.1, thenDragTo: end)
            } else if back.exists && back.isHittable { back.tap() }
            else if let railBack { railBack.tap() }
            else { XCTFail("No actionable native Friends back control"); return }
            XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
        }
    }

    @MainActor
    func testRepeatedFriendsEntryRetainsSettledContentAndAccountUsername() {
        for empty in [true, false] {
            let app = XCUIApplication()
            app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_FRIENDS_DELAY_REFRESH"]
            if empty { app.launchArguments.append("UITEST_FRIENDS_EMPTY") }
            app.launch()
            showAccount(app)
            let username = app.staticTexts["account-current-username"]
            let friends = app.buttons["account-friends"]
            XCTAssertTrue(username.waitForExistence(timeout: 8))
            XCTAssertTrue(friends.exists)
            let originalUsername = username.frame
            let originalFriends = friends.frame
            for _ in 0..<2 {
                friends.tap()
                XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 5))
                let content = empty ? app.staticTexts["No Friends Yet"] : app.buttons["Accept"]
                XCTAssertTrue(content.waitForExistence(timeout: 2))
                XCTAssertFalse(app.descendants(matching: .any)["friends-loading"].exists)
                // On folded/unfolded Duo the native Back control can live in
                // the side rail instead of the navigation bar (as in the app's
                // existing layout regression tests).
                let titledBack = app.navigationBars.buttons["Account"]
                let railBack = app.buttons["BackButton"]
                let back = titledBack.exists ? titledBack : (railBack.exists ? railBack : app.navigationBars["Friends"].buttons.firstMatch)
                XCTAssertTrue(back.waitForExistence(timeout: 5))
                back.tap()
                XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
                XCTAssertTrue(username.exists, "The previously confirmed username must not disappear on return")
                XCTAssertEqual(username.frame.minY, originalUsername.minY, accuracy: 2)
                XCTAssertEqual(friends.frame.minY, originalFriends.minY, accuracy: 2)
            }
            app.terminate()
        }
    }

    @MainActor
    func testFriendsEmptyStateUsesToolbarAndClearAddAction() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_FRIENDS_EMPTY"]
        app.launch()
        showAccount(app)
        app.buttons["account-friends"].tap()
        let toolbar = app.buttons["friends-add"]
        let empty = app.buttons["friends-empty-add"]
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        XCTAssertTrue(toolbar.exists)
        let emptyTitle = app.staticTexts["No Friends Yet"]
        XCTAssertTrue(emptyTitle.exists)
        let navBar = app.navigationBars["Friends"]
        XCTAssertTrue(navBar.exists)
        let center = (navBar.frame.maxY + app.frame.maxY) / 2
        let content = emptyTitle.frame.union(empty.frame)
        XCTAssertLessThan(abs(content.midY - center), app.frame.height * 0.08,
                          "True empty Friends should be centered below the navigation bar")
        XCTAssertFalse(app.staticTexts["Requests"].exists)
        XCTAssertFalse(app.staticTexts["Sent"].exists)
        empty.tap()
        XCTAssertTrue(app.navigationBars["Add Friend"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.searchFields.firstMatch.exists)
        XCTAssertTrue(app.buttons["friends-scan-card"].exists)
    }

    @MainActor
    func testFriendLookupFailureAndEditedQueryNeverSendStalePreview() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.launch()
        showAccount(app)
        app.buttons["account-friends"].tap()
        let add = app.buttons["friends-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("lookup_error\n")
        XCTAssertTrue(app.descendants(matching: .any)["friends-lookup-error"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["friends-no-match"].exists)
        XCTAssertFalse(app.buttons["Send Request"].exists)
        replaceSearch(field, with: "missing_person")
        field.typeText("\n")
        XCTAssertTrue(app.descendants(matching: .any)["friends-no-match"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Send Request"].exists)
        replaceSearch(field, with: "arc_friend")
        field.typeText("\n")
        XCTAssertTrue(app.staticTexts["Arc Friend"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Send Request"].exists)
        field.tap()
        field.typeText("x")
        XCTAssertTrue(app.buttons["Send Request"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor
    func testPrefixDiscoveryAndOptInPreference() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.launch()
        showAccount(app)
        app.buttons["account-friends"].tap()
        let add = app.buttons["friends-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("a")
        let person = app.buttons["friends-candidate-arc_friend"]
        XCTAssertTrue(person.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Send Request"].exists)
        field.typeText("R")
        XCTAssertTrue(person.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Send Request"].exists)
        person.tap()
        XCTAssertTrue(app.buttons["Send Request"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        replaceSearch(field, with: "missing_person")
        XCTAssertTrue(app.descendants(matching: .any)["friends-no-match"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Send Request"].exists)
        field.tap()
        replaceSearch(field, with: "")
        XCTAssertFalse(person.exists)
        XCTAssertFalse(app.descendants(matching: .any)["friends-no-match"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["friends-lookup-progress"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["friends-lookup-error"].exists)
        let toggle = app.switches["friends-discoverability"]
        if !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        tapDiscoverySwitch(toggle)
        let enabled = NSPredicate(format: "value == %@", "1")
        expectation(for: enabled, evaluatedWith: toggle)
        waitForExpectations(timeout: 5)
        tapDiscoverySwitch(toggle)
        let disabled = NSPredicate(format: "value == %@", "0")
        expectation(for: disabled, evaluatedWith: toggle)
        waitForExpectations(timeout: 5)
    }

    @MainActor
    private func tapDiscoverySwitch(_ toggle: XCUIElement) {
        // Native SwiftUI exposes both the labeled row and its nested UISwitch.
        // Tap the actual control, not the row's center.
        let control = toggle.switches.firstMatch
        XCTAssertTrue(control.wait(for: \.isHittable, toEqual: true, timeout: 5))
        control.tap()
    }

    @MainActor
    private func openBlockedPeople(_ app: XCUIApplication) {
        // Secondary navigation actions have a native More overflow on compact widths.
        let blocked = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "friends-blocked-people", "Blocked People")).firstMatch
        if !blocked.exists {
            let overflow = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["TopOverflowBarButtonItem", "BottomOverflowBarButtonItem"])).firstMatch
            XCTAssertTrue(overflow.wait(for: \.isHittable, toEqual: true, timeout: 8))
            overflow.tap()
        }
        XCTAssertTrue(blocked.wait(for: \.isHittable, toEqual: true, timeout: 8))
        blocked.tap()
        XCTAssertTrue(app.navigationBars["Blocked People"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testBlockPreviewAndUnblockDoNotRestoreFriendship() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.launch()
        showAccount(app)
        app.buttons["account-friends"].tap()
        let add = app.buttons["friends-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("arc_friend")
        XCTAssertTrue(app.buttons["Send Request"].waitForExistence(timeout: 8))
        let block = app.buttons["friends-block-preview"]
        if !block.isHittable { app.swipeUp() }
        block.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        app.alerts.firstMatch.buttons["Block"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        openBlockedPeople(app)
        let unblock = app.buttons["friends-unblock-arc_friend"]
        XCTAssertTrue(unblock.waitForExistence(timeout: 8))
        unblock.tap()
        app.alerts.firstMatch.buttons["Unblock"].tap()
        XCTAssertTrue(app.staticTexts["No Blocked People"].waitForExistence(timeout: 8))
        app.navigationBars["Blocked People"].buttons["Close"].tap()
        XCTAssertFalse(app.descendants(matching: .any)["friends-sent-arc_friend"].exists)
    }

    @MainActor
    func testBlockAcceptedFriendFromHistoryAndRecoverBlockedListWithoutRestoringFriend() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_FRIENDS_BLOCKED_PEOPLE_ERROR"]
        app.launch()
        showAccount(app)
        app.buttons["account-friends"].tap()
        let accept = app.buttons["Accept"]
        XCTAssertTrue(accept.waitForExistence(timeout: 8))
        accept.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        app.alerts.firstMatch.buttons["Accept"].tap()
        let friend = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Violet Viewer")).firstMatch
        XCTAssertTrue(friend.waitForExistence(timeout: 8))
        friend.tap()
        XCTAssertTrue(app.staticTexts["Recent Watches"].waitForExistence(timeout: 8))
        app.buttons["Friend Options"].tap()
        app.buttons["Block"].tap()
        let confirm = app.alerts.firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Recent Watches"].waitForExistence(timeout: 5))
        app.buttons["Friend Options"].tap()
        app.buttons["Block"].tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Block"].tap()
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 8))
        XCTAssertFalse(friend.exists)
        openBlockedPeople(app)
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["No Blocked People"].exists)
        app.buttons["Try Again"].tap()
        let unblock = app.buttons["friends-unblock-violet_viewer"]
        XCTAssertTrue(unblock.waitForExistence(timeout: 8))
        unblock.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        app.alerts.firstMatch.buttons["Unblock"].tap()
        XCTAssertTrue(app.staticTexts["No Blocked People"].waitForExistence(timeout: 8))
        app.navigationBars["Blocked People"].buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 5))
        XCTAssertFalse(friend.exists)
        XCTAssertFalse(app.navigationBars["Recent Watch History"].exists)
    }

    @MainActor
    func testDiscoverabilityFailureRequiresReadbackBeforeRetry() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_FRIENDS_DISCOVERY_ERROR"]
        app.launch()
        showAccount(app)
        app.buttons["account-friends"].tap()
        let add = app.buttons["friends-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let toggle = app.switches["friends-discoverability"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        if !toggle.isHittable { app.swipeUp() }
        XCTAssertEqual(toggle.value as? String, "0")
        tapDiscoverySwitch(toggle)
        XCTAssertTrue(app.buttons["Retry Preference"].waitForExistence(timeout: 5))
        XCTAssertFalse(toggle.exists)
        app.buttons["Retry Preference"].tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        tapDiscoverySwitch(toggle)
        expectation(for: NSPredicate(format: "value == %@", "1"), evaluatedWith: toggle)
        waitForExpectations(timeout: 5)
        app.navigationBars["Add Friend"].buttons["Close"].tap()
        XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 8))
        add.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        XCTAssertEqual(toggle.value as? String, "1")
    }

    @MainActor
    func testFriendLookupProgressAndRequestConsentUseExactFixture() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS"]
        app.launch()
        showAccount(app)
        app.buttons["account-friends"].tap()
        let add = app.buttons["friends-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("slow_friend\n")
        XCTAssertTrue(app.descendants(matching: .any)["friends-lookup-progress"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Send Request"].exists)
        let send = app.buttons["Send Request"]
        XCTAssertTrue(send.waitForExistence(timeout: 12))
        send.tap()
        let confirmation = app.alerts.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "existing and future recent watches")).firstMatch.exists)
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(send.exists)
        send.tap()
        confirmation.buttons["Send Request"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["friends-request-progress"].waitForExistence(timeout: 5))
        if app.buttons["Send Request"].exists {
            XCTAssertFalse(app.buttons["Send Request"].isEnabled)
        }
        XCTAssertTrue(app.navigationBars["Friends"].waitForExistence(timeout: 12))
        let sent = app.descendants(matching: .any)["friends-sent-slow_friend"]
        XCTAssertTrue(sent.waitForExistence(timeout: 8))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "friends-sent-slow_friend").count, 1)
    }

    @MainActor
    func testFriendsRequestControlsRemainAccessibleAtLargeText() {
        let app = XCUIApplication()
        app.launchArguments += ["UITEST_MODE", "UITEST_FRIENDS", "UITEST_ACCESSIBILITY_TEXT",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
        app.launch()
        showAccount(app)
        let friends = app.buttons["account-friends"]
        if !friends.isHittable { app.swipeUp() }
        friends.tap()
        let accept = app.buttons["Accept"]
        XCTAssertTrue(accept.waitForExistence(timeout: 8))
        if !accept.isHittable { app.swipeUp() }
        XCTAssertTrue(accept.isHittable)
        XCTAssertTrue(app.buttons["Decline"].exists)
        XCTAssertTrue(app.buttons["friends-add"].exists)
        accept.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.firstMatch.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "existing and future recent watches")).firstMatch.exists)
        app.alerts.firstMatch.buttons["Cancel"].tap()
        XCTAssertFalse(app.navigationBars["Recent Watch History"].exists)
    }

    @MainActor
    private func replaceSearch(_ field: XCUIElement, with value: String) {
        field.tap()
        let clear = field.buttons["Clear text"]
        if clear.exists {
            clear.tap()
            field.tap()
        } else if let current = field.value as? String {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(value)
    }

    @MainActor
    private func showAccount(_ app: XCUIApplication) {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 15))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        let account = app.buttons["settings-account"]
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.tap()
        XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 5))
    }
}
