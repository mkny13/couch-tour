import AppKit
import XCTest

final class CouchTourUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["COUCHTOUR_UI_TEST_MODE"] = "1"
        app.launchEnvironment["COUCHTOUR_IN_MEMORY_KEYCHAIN"] = "1"
        app.launch()
    }

    func testSortControlReordersShows() {
        // A `.menu` Picker surfaces as a pop-up button on macOS, so match by identifier only.
        let sort = app.descendants(matching: .any)["uih.sort"].firstMatch
        XCTAssertTrue(sort.waitForExistence(timeout: 10))

        let newer = app.staticTexts["1998-12-31"]
        let older = app.staticTexts["1997-11-22"]
        XCTAssertTrue(newer.exists)
        XCTAssertTrue(older.exists)
        XCTAssertLessThan(newer.frame.minY, older.frame.minY)

        sort.click()
        let oldestFirst = app.menuItems["Date (Oldest First)"]
        XCTAssertTrue(oldestFirst.waitForExistence(timeout: 5))
        oldestFirst.click()

        let reordered = expectation(for: NSPredicate { _, _ in older.frame.minY < newer.frame.minY },
                                    evaluatedWith: nil)
        wait(for: [reordered], timeout: 5)
    }

    func testTagFilterNarrowsShowList() {
        let tag = app.descendants(matching: .any)["uih.tag"].firstMatch
        XCTAssertTrue(tag.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["1997-11-22"].exists)

        tag.click()
        let jam = app.menuItems["jam"]
        XCTAssertTrue(jam.waitForExistence(timeout: 5))
        jam.click()

        XCTAssertTrue(app.staticTexts["1998-12-31"].waitForExistence(timeout: 5))
        let gone = expectation(for: NSPredicate(format: "exists == false"),
                               evaluatedWith: app.staticTexts["1997-11-22"])
        wait(for: [gone], timeout: 5)
    }

    func testRowContextMenuHasExpectedActions() {
        let row = app.staticTexts["1998-12-31"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))

        row.rightClick()
        XCTAssertTrue(app.menuItems["Open Show"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.menuItems["Mark Completed"].exists)
        XCTAssertTrue(app.menuItems["Remove from List"].exists)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testLargeArtworkShowsDateBadge() {
        let large = app.descendants(matching: .any)["uih.artwork.large"].firstMatch
        XCTAssertTrue(large.waitForExistence(timeout: 10))
        // The label comes from ArtworkView itself (artist + badge); the harness adds no override.
        XCTAssertTrue(large.label.contains("1980-01-02"), "label was: \(large.label)")
    }

    func testLikedTrackResolutionErrorAppearsWithRows() {
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "library"
        app.launch()

        let row = app.buttons["library.row.liked-uih-liked-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()

        let error = app.staticTexts["library.play_error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        // A SwiftUI Text surfaces its string as the element's value, not its label.
        let message = error.value as? String ?? ""
        XCTAssertTrue(message.contains("Harness Liked Track"), "value was: \(message)")
        XCTAssertTrue(row.exists)
    }

    /// #1086: an M3U started on another device resumes from a synced record alone, and one
    /// with no record anywhere tells the user to open it here instead of failing silently.
    func testM3uRowResumesFromSyncedRecordAndExplainsAMissingOne() {
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "m3u_resume"
        app.launch()

        let message = "Open this playlist once on this device to resume it"
        for (id, expected) in [
            ("uih.m3u_synced_resume", "resolved:true:2"),
            ("uih.m3u_missing_resume", message),
            ("uih.m3u_missing_open", message),
        ] {
            let text = app.staticTexts[id]
            XCTAssertTrue(text.waitForExistence(timeout: 10), "\(id) not found")
            let resolved = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in ((text.value as? String) ?? text.label) == expected },
                object: nil)
            XCTAssertEqual(XCTWaiter().wait(for: [resolved], timeout: 10), .completed,
                           "\(id) was: \((text.value as? String) ?? text.label)")
        }
        // The row itself carries the message, once: only the record-less playlist shows it.
        let notices = app.staticTexts.matching(identifier: "listening.missing_m3u_record")
        XCTAssertTrue(notices.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual((notices.firstMatch.value as? String) ?? notices.firstMatch.label, message)
    }

    func testLikedTrackResolutionPreservesTransientRequestError() {
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "resume_transient_error"
        app.launch()

        let statusText = app.staticTexts["uih.resume_status"]
        let expectedCode = URLError(.notConnectedToInternet).errorCode
        let expectedText = "URLError:\(expectedCode)"
        // The element renders "pending" before the harness `.task` finishes, so existence
        // alone isn't completion; wait for the injected result itself.
        let resolved = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                ((statusText.value as? String) ?? statusText.label) == expectedText
            },
            object: nil
        )
        XCTAssertEqual(XCTWaiter().wait(for: [resolved], timeout: 10), .completed,
                       "status was: \((statusText.value as? String) ?? statusText.label)")
        let actual = (statusText.value as? String) ?? statusText.label
        XCTAssertEqual(actual, expectedText)

        let invalidIdText = app.staticTexts["uih.invalid_id_status"]
        XCTAssertTrue(invalidIdText.waitForExistence(timeout: 5))
        let invalidIdActual = (invalidIdText.value as? String) ?? invalidIdText.label
        XCTAssertEqual(invalidIdActual, "ResumeError.unresumable")

        let missingTrackText = app.staticTexts["uih.missing_track_status"]
        XCTAssertTrue(missingTrackText.waitForExistence(timeout: 5))
        let missingTrackActual = (missingTrackText.value as? String) ?? missingTrackText.label
        XCTAssertEqual(missingTrackActual, "ResumeError.unresumable")

        let unplayableTrackText = app.staticTexts["uih.unplayable_track_status"]
        XCTAssertTrue(unplayableTrackText.waitForExistence(timeout: 5))
        let unplayableTrackActual = (unplayableTrackText.value as? String) ?? unplayableTrackText.label
        XCTAssertEqual(unplayableTrackActual, "ResumeError.unresumable")
    }

    func testResumeStartIndexFollowsTrackTitleAfterEdit() {
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "resume_start_index"
        app.launch()

        for (id, expected) in [("uih.start_index_insert", "2"), ("uih.start_index_removed", "1")] {
            let text = app.staticTexts[id]
            XCTAssertTrue(text.waitForExistence(timeout: 10))
            let resolved = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in ((text.value as? String) ?? text.label) == expected },
                object: nil
            )
            XCTAssertEqual(XCTWaiter().wait(for: [resolved], timeout: 10), .completed,
                           "\(id) was: \((text.value as? String) ?? text.label)")
        }
    }

    func testIdleSyncUpdatesLoadedTrackAndForwardsStores() {
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "idle_sync"
        app.launch()

        let checks = [
            ("uih.idle_sync_loaded", "show:1998-12-31:2:It Makes No Difference:playing=false"),
            ("uih.idle_sync_forwarded", "forwarded"),
            ("uih.idle_sync_missing_store", "ResumeError.unresumable"),
        ]
        for (id, expected) in checks {
            let text = app.staticTexts[id]
            XCTAssertTrue(text.waitForExistence(timeout: 10), "\(id) not found")
            let resolved = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in ((text.value as? String) ?? text.label) == expected },
                object: nil
            )
            XCTAssertEqual(XCTWaiter().wait(for: [resolved], timeout: 10), .completed,
                           "\(id) was: \((text.value as? String) ?? text.label)")
        }
    }

    func testPlayerRailContentStaysInsideRailInDarkMode() {
        // #957: in dark mode the rail's ambient wash widened its layout and shifted the
        // content 24pt left over the rail's leading border.
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "external_rail"
        app.launchArguments += ["-app_theme_mode", "dark"]
        app.launch()

        let scheme = app.staticTexts["uih.color_scheme"]
        XCTAssertTrue(scheme.waitForExistence(timeout: 10))
        XCTAssertEqual((scheme.value as? String) ?? scheme.label, "dark", "theme launch argument did not apply")

        let native = app.buttons["Play phish.in fixture"]
        XCTAssertTrue(native.waitForExistence(timeout: 10))
        native.click()

        let rail = app.descendants(matching: .any)["player.rail"].firstMatch
        let header = rail.staticTexts["NOW PLAYING"]
        XCTAssertTrue(header.waitForExistence(timeout: 10), "rail header not found")
        let inset = header.frame.minX - rail.frame.minX
        // Without the fix the rail measured 440pt (the wash's width), not its fixed 392pt, and the
        // header's 20pt inset was relative to that wider frame, 24pt left of the drawn border.
        XCTAssertEqual(rail.frame.width, 392, accuracy: 1, "rail is \(rail.frame.width)pt wide, not 392pt")
        XCTAssertGreaterThanOrEqual(inset, 16, "rail header starts \(inset)pt from the rail's leading edge")
        XCTAssertLessThanOrEqual(header.frame.maxX, rail.frame.maxX, "rail header extends past the rail")
    }

    // External archive/M3U tracks get a local like (#1027, #1039: `likeTargetFor` returns
    // `.external` and `playerLikeInfo` supplies an `externalLikeKey`), so the heart stays.
    func testPlayerRailShowsLocalLikeForExternalSources() {
        for source in ["archive", "m3u"] {
            app.terminate()
            app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "external_rail"
            app.launchEnvironment["COUCHTOUR_UI_TEST_SOURCE"] = source
            app.launch()

            let rail = app.descendants(matching: .any)["player.rail"].firstMatch
            let like = rail.descendants(matching: .any)["player.rail.like"].firstMatch
            let native = app.buttons["Play phish.in fixture"]
            XCTAssertTrue(native.waitForExistence(timeout: 10))
            native.click()
            XCTAssertTrue(like.waitForExistence(timeout: 10), "Native track should show the heart")

            let play = app.buttons["externalsource.play"]
            XCTAssertTrue(play.waitForExistence(timeout: 10))
            play.click()
            XCTAssertTrue(rail.staticTexts["External fixture track"].waitForExistence(timeout: 10))
            XCTAssertTrue(like.waitForExistence(timeout: 10), "\(source) track should show a local like heart")
        }
    }

    func testExternalSourceHighlightsPlayingTrack() {
        for (source, secondIndex, secondTrack) in [("archive", 3, "Set two closer"), ("m3u", 1, "Second M3U track")] {
            app.terminate()
            app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "external_rail"
            app.launchEnvironment["COUCHTOUR_UI_TEST_SOURCE"] = source
            app.launch()

            let rail = app.descendants(matching: .any)["player.rail"].firstMatch
            let play = app.buttons["externalsource.play"]
            XCTAssertTrue(play.waitForExistence(timeout: 10), "Play button missing for \(source)")
            play.click()

            XCTAssertTrue(rail.staticTexts["External fixture track"].waitForExistence(timeout: 10))
            let firstRow = app.descendants(matching: .any)["externalsource.track.0"].firstMatch
            XCTAssertTrue(firstRow.waitForExistence(timeout: 5), "\(source): row 0 missing")
            XCTAssertTrue(firstRow.staticTexts["externalsource.track.playing"].waitForExistence(timeout: 5),
                          "\(source): PLAYING tag should appear on track 0 after pressing Play")

            let targetRow = app.descendants(matching: .any)["externalsource.track.\(secondIndex)"].firstMatch
            XCTAssertTrue(targetRow.waitForExistence(timeout: 10), "\(source): row '\(secondTrack)' not found")
            targetRow.click()

            XCTAssertTrue(rail.staticTexts[secondTrack].waitForExistence(timeout: 10))
            XCTAssertTrue(targetRow.staticTexts["externalsource.track.playing"].waitForExistence(timeout: 5),
                          "\(source): PLAYING tag should move to '\(secondTrack)' after clicking it")
            XCTAssertFalse(firstRow.staticTexts["externalsource.track.playing"].exists,
                           "\(source): PLAYING tag should leave track 0")
        }
    }

    func testHomeShowsLoadingSpinnerUntilLoaded() {
        app.terminate()
        // setUp launches the UI-test harness, which has no Home; the spinner lives on the real
        // Home screen, so launch the app proper with only the loading hook set.
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launchEnvironment["COUCHTOUR_UI_TEST_HOME_LOADING"] = "1"
        app.launch()

        let homeNav = app.descendants(matching: .any)["sidebar.nav.home"].firstMatch
        XCTAssertTrue(homeNav.waitForExistence(timeout: 10), "sidebar.nav.home not present after launch")
        homeNav.click()

        let spinner = app.descendants(matching: .any)["home.loading"].firstMatch
        XCTAssertTrue(spinner.waitForExistence(timeout: 10), "Home should show a spinner while loading")
    }

    func testArtistsScreenExposesArtistsList() {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launchEnvironment["COUCHTOUR_UI_TEST_ARTISTS"] = "1"
        app.launch()

        let nav = app.descendants(matching: .any)["sidebar.nav.artists"].firstMatch
        XCTAssertTrue(nav.waitForExistence(timeout: 10))
        nav.click()

        let screen = app.descendants(matching: .any)["artists.screen"].firstMatch
        XCTAssertTrue(screen.waitForExistence(timeout: 10))

        let list = app.descendants(matching: .any)["artists.list"].firstMatch
        if !list.waitForExistence(timeout: 10) {
            print("AXDUMP-BEGIN\n\(app.debugDescription)\nAXDUMP-END")
            XCTFail("artists.list not found")
        }

        let moeRow = app.descendants(matching: .any)["artists.row.relisten.moe"].firstMatch
        XCTAssertTrue(moeRow.waitForExistence(timeout: 10), "artists.row.relisten.moe not found in artists.list")
        moeRow.click()

        let artistScreen = app.descendants(matching: .any)["artist.screen"].firstMatch
        XCTAssertTrue(artistScreen.waitForExistence(timeout: 10), "artist.screen not found after clicking moe row")
    }

    func testNavReachesEveryDestination() {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launchEnvironment["COUCHTOUR_UI_TEST_ARTISTS"] = "1"
        app.launch()

        // Each sidebar nav item is a top-level destination. Clicking one must REPLACE the
        // path with exactly that route (AppModel.jump(to:)), not append it on top of
        // whatever was already on the stack. The toolbar breadcrumb exposes the full
        // path as its accessibility label ("Breadcrumb: Couch Tour, Artists, Search"),
        // so it is the discriminating signal: after a top-level jump the trail must name
        // exactly one destination. An append implementation would leave prior
        // destinations on the stack and the trail would grow, which these assertions
        // catch (#721). Reachability of each screen is kept below.
        let destinations: [(nav: String, screen: String, crumb: String?)] = [
            ("sidebar.nav.home", "home.screen", "Couch Tour"),
            ("sidebar.nav.artists", "artists.screen", "Couch Tour, Artists"),
            ("sidebar.nav.search", "search.screen", "Couch Tour, Search"),
            ("sidebar.nav.library", "library.screen", "Couch Tour, Playlists"),
            ("sidebar.nav.history", "history.screen", "Couch Tour, Listening"),
            // Settings opens its own window (openSettings()) rather than pushing onto
            // the NavigationStack, so there is no path depth to assert there.
            ("sidebar.nav.settings", "settings.screen", nil),
        ]

        for dest in destinations {
            let nav = app.descendants(matching: .any)[dest.nav].firstMatch
            XCTAssertTrue(nav.waitForExistence(timeout: 10), "Sidebar nav item \(dest.nav) not found")
            nav.click()

            let screen = app.descendants(matching: .any)[dest.screen].firstMatch
            XCTAssertTrue(screen.waitForExistence(timeout: 10),
                          "Screen identifier \(dest.screen) not found after clicking \(dest.nav)")

            if let crumb = dest.crumb {
                let expected = "Breadcrumb: \(crumb)"
                // Re-query inside the predicate: SwiftUI rebuilds the breadcrumb on
                // each path change, so a stale element reference would otherwise read
                // exists=false and mask the trail we are checking.
                let trail = expectation(for: NSPredicate { _, _ in
                    let breadcrumb = self.app.descendants(matching: .any)
                        .matching(NSPredicate(format: "label BEGINSWITH[cd] 'Breadcrumb:'"))
                        .firstMatch
                    return breadcrumb.exists && breadcrumb.label == expected
                }, evaluatedWith: nil)
                wait(for: [trail], timeout: 10)
            }

            if dest.screen == "settings.screen" {
                app.typeKey("w", modifierFlags: .command)
            }
        }

        let homeNav = app.descendants(matching: .any)["sidebar.nav.home"].firstMatch
        XCTAssertTrue(homeNav.waitForExistence(timeout: 10))
        homeNav.click()
        XCTAssertTrue(app.descendants(matching: .any)["home.screen"].firstMatch.waitForExistence(timeout: 10))
    }

    func testClearingQueryKeepsSidebarSearchOpen() {
        // Clearing the query used to pop `.search` even when the sidebar opened it, so the
        // in-page clear button threw the user (and the smoke journeys) off the Search screen (#730).
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launch()

        let nav = app.descendants(matching: .any)["sidebar.nav.search"].firstMatch
        XCTAssertTrue(nav.waitForExistence(timeout: 10))
        nav.click()

        let field = app.descendants(matching: .any)["search.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("moe")

        let clear = app.descendants(matching: .any)["search.clear"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        // Clear from the keyboard: at the default window width search.clear sits under the
        // player rail and a mouse click doesn't reach it (#739).
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])

        // search.clear only exists while the query is non-empty. waitForExistence returns as soon
        // as it exists, so wait for it to go away instead.
        let cleared = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: clear)
        wait(for: [cleared], timeout: 10)
        XCTAssertTrue(app.descendants(matching: .any)["search.screen"].firstMatch.exists,
                      "clearing the query closed the Search screen opened from the sidebar")
    }

    func testClearButtonClearsQueryWithMouseClick() {
        // At default and minimum window widths, search.screen must fit the center pane with
        // search.clear clickable via mouse (not drawn under PlayerRailView, #739).
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launch()

        let nav = app.descendants(matching: .any)["sidebar.nav.search"].firstMatch
        XCTAssertTrue(nav.waitForExistence(timeout: 10))
        nav.click()

        let field = app.descendants(matching: .any)["search.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("moe")

        let clear = app.descendants(matching: .any)["search.clear"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 10))

        // Assert search.screen fits inside the center pane:
        // search.screen and search.clear must not extend beyond the left edge of PlayerRailView.
        let searchScreen = app.descendants(matching: .any)["search.screen"].firstMatch
        XCTAssertTrue(searchScreen.waitForExistence(timeout: 10))
        let playerRail = app.descendants(matching: .any)["player.rail"].firstMatch
        XCTAssertTrue(playerRail.waitForExistence(timeout: 10), "player.rail not found in accessibility hierarchy")
        let railLeftEdge = playerRail.frame.minX
        XCTAssertLessThanOrEqual(searchScreen.frame.maxX, railLeftEdge + 1,
                                 "search.screen extends under PlayerRailView: screen maxX \(searchScreen.frame.maxX) > rail left edge \(railLeftEdge)")
        XCTAssertLessThanOrEqual(clear.frame.maxX, railLeftEdge + 1,
                                 "search.clear extends under PlayerRailView: clear maxX \(clear.frame.maxX) > rail left edge \(railLeftEdge)")

        clear.click()

        // search.clear only exists while the query is non-empty. Assert it disappears after the click
        // and that the query field is cleared.
        let cleared = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: clear)
        wait(for: [cleared], timeout: 10)
        XCTAssertEqual((field.value as? String) ?? "", "", "search.field was not empty after clicking clear button")
        XCTAssertTrue(searchScreen.exists,
                      "clearing the query closed the Search screen opened from the sidebar")
    }

    func testColdStartPresentsSidebarNavHome() {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launch()

        let homeNav = app.descendants(matching: .any)["sidebar.nav.home"].firstMatch
        XCTAssertTrue(homeNav.waitForExistence(timeout: 10), "sidebar.nav.home not present after fresh launch")
        XCTAssertTrue(homeNav.isHittable, "sidebar.nav.home not hittable after fresh launch")
    }

    func testColdStartPresentsSidebarNavSearch() {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launch()

        let searchNav = app.descendants(matching: .any)["sidebar.nav.search"].firstMatch
        XCTAssertTrue(searchNav.waitForExistence(timeout: 10), "sidebar.nav.search not present after fresh launch")
        XCTAssertTrue(searchNav.isHittable, "sidebar.nav.search not hittable after fresh launch")
    }

    func testHomeSectionsPresentAfterRelaunch() {
        // Home renders each section's identifier even when empty, so a relaunch must expose all three.
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launch()

        let homeNav = app.descendants(matching: .any)["sidebar.nav.home"].firstMatch
        XCTAssertTrue(homeNav.waitForExistence(timeout: 10))
        homeNav.click()

        for id in ["home.in_progress", "home.next_tour_stops", "home.discover"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: 15),
                          "\(id) missing after relaunch")
        }
    }

    func testNextStopChipNavigatesToShowDetailWithoutOpeningTourPicker() {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launchEnvironment["COUCHTOUR_UI_TEST_NEXT_STOP"] = "1"
        app.launch()

        let homeNav = app.descendants(matching: .any)["sidebar.nav.home"].firstMatch
        XCTAssertTrue(homeNav.waitForExistence(timeout: 10), "sidebar.nav.home not present after launch")
        homeNav.click()

        let chip = app.descendants(matching: .any)["home.next_tour_stops.chip.phishin.phish"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "Next stop chip not found in home.next_tour_stops")
        // The row's centre now hosts the venue link (#924), so click its trailing gap, which
        // only the row itself handles.
        chip.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).click()

        let showDetail = app.descendants(matching: .any)["show.detail"].firstMatch
        if !showDetail.waitForExistence(timeout: 10) {
            print("AXDUMP-BEGIN\n\(app.debugDescription)\nAXDUMP-END")
            XCTFail("show.detail not present after clicking next stop chip")
        }

        let tourPicker = app.descendants(matching: .any)["tour_picker.sheet"].firstMatch
        XCTAssertFalse(tourPicker.exists, "tour picker sheet was presented")
        XCTAssertFalse(app.sheets.firstMatch.exists, "a sheet was presented")
    }

    // MARK: - Entity links (#909)

    /// Launches Home with the stubbed Phish next-tour-stop row, whose artist, date and venue
    /// are each an `EntityLink`.
    private func launchHomeWithNextStop() {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launchEnvironment["COUCHTOUR_UI_TEST_NEXT_STOP"] = "1"
        app.launch()
        let homeNav = app.descendants(matching: .any)["sidebar.nav.home"].firstMatch
        XCTAssertTrue(homeNav.waitForExistence(timeout: 10), "sidebar.nav.home not present after launch")
        homeNav.click()
    }

    private func clickLink(_ identifier: String, expecting screen: String, file: StaticString = #filePath, line: UInt = #line) {
        let link = app.descendants(matching: .any)[identifier].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "\(identifier) not found", file: file, line: line)
        // Click the link's centre by coordinate: XCUITest's hittable check rejects these links
        // because the row's clickableRow button sits behind them in the same frame. The
        // destination assertion below still requires the link itself to navigate.
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let destination = app.descendants(matching: .any)[screen].firstMatch
        if !destination.waitForExistence(timeout: 10) {
            print("AXDUMP-BEGIN\n\(app.debugDescription)\nAXDUMP-END")
            XCTFail("\(screen) not present after clicking \(identifier)", file: file, line: line)
        }
    }

    func testDateLinkOpensTheShow() {
        launchHomeWithNextStop()
        clickLink("home.nextstop.link.date", expecting: "show.detail")
    }

    func testArtistLinkOpensTheArtist() {
        launchHomeWithNextStop()
        clickLink("home.nextstop.link.artist", expecting: "artist.screen")
    }

    func testVenueLinkOpensTheVenue() {
        launchHomeWithNextStop()
        clickLink("home.nextstop.link.venue", expecting: "venue.screen")
    }

    func testHomeAtMinimumWidthDoesNotSqueezeSidebarOrOverlapInProgress() {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launchEnvironment["COUCHTOUR_UI_TEST_NEXT_STOP"] = "1"
        app.launchEnvironment["COUCHTOUR_UI_TEST_IN_PROGRESS"] = "1"
        app.launchEnvironment["COUCHTOUR_UI_TEST_ARTISTS"] = "1"
        app.launchEnvironment["COUCHTOUR_UI_TEST_WINDOW_WIDTH"] = "1130"
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        XCTAssertEqual(window.frame.width, 1130, accuracy: 2, "window width should be 1130pt")

        // Measure sidebar width on Artists first as the reference width.
        let artistsNav = app.descendants(matching: .any)["sidebar.nav.artists"].firstMatch
        XCTAssertTrue(artistsNav.waitForExistence(timeout: 10))
        artistsNav.click()

        let artistsScreen = app.descendants(matching: .any)["artists.screen"].firstMatch
        XCTAssertTrue(artistsScreen.waitForExistence(timeout: 10))
        let artistsSidebarWidth = artistsScreen.frame.minX - window.frame.minX

        // Navigate to Home and wait for both Next Tour Stops and In Progress cards.
        let homeNav = app.descendants(matching: .any)["sidebar.nav.home"].firstMatch
        XCTAssertTrue(homeNav.waitForExistence(timeout: 10))
        homeNav.click()

        let homeScreen = app.descendants(matching: .any)["home.screen"].firstMatch
        XCTAssertTrue(homeScreen.waitForExistence(timeout: 10))
        let nextTourStops = app.descendants(matching: .any)["home.next_tour_stops"].firstMatch
        XCTAssertTrue(nextTourStops.waitForExistence(timeout: 10))
        let inProgressArtist = app.descendants(matching: .any)["home.inprogress.link.artist"].firstMatch
        XCTAssertTrue(inProgressArtist.waitForExistence(timeout: 10))

        // 1. Sidebar width on Home must match Artists (~236pt) and not overlap home.screen.
        let homeSidebarWidth = homeScreen.frame.minX - window.frame.minX
        XCTAssertEqual(homeSidebarWidth, artistsSidebarWidth, accuracy: 2,
                       "Home squeezed sidebar to \(homeSidebarWidth)pt (Artists: \(artistsSidebarWidth)pt)")
        XCTAssertLessThanOrEqual(artistsNav.frame.maxX, homeScreen.frame.minX + 1,
                                 "sidebar button (\(artistsNav.frame.maxX)) overlaps home.screen (\(homeScreen.frame.minX))")

        // 2. Home and Next Tour Stops must not run under PlayerRailView.
        let playerRail = app.descendants(matching: .any)["player.rail"].firstMatch
        XCTAssertTrue(playerRail.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(homeScreen.frame.maxX, playerRail.frame.minX + 1,
                                 "home.screen (\(homeScreen.frame.maxX)) runs under player.rail (\(playerRail.frame.minX))")
        XCTAssertLessThanOrEqual(nextTourStops.frame.maxX, playerRail.frame.minX + 1,
                                 "home.next_tour_stops (\(nextTourStops.frame.maxX)) runs under player.rail (\(playerRail.frame.minX))")

        // 3. Clicking first In Progress card's artist opens artist.screen.
        inProgressArtist.click()
        let artistScreen = app.descendants(matching: .any)["artist.screen"].firstMatch
        XCTAssertTrue(artistScreen.waitForExistence(timeout: 10),
                      "clicking first In Progress card's artist did not open artist.screen")

        // Return to Home and click first In Progress card's date to open show.detail.
        homeNav.click()
        let inProgressDate = app.descendants(matching: .any)["home.inprogress.link.date"].firstMatch
        XCTAssertTrue(inProgressDate.waitForExistence(timeout: 10))
        inProgressDate.click()
        let showDetail = app.descendants(matching: .any)["show.detail"].firstMatch
        XCTAssertTrue(showDetail.waitForExistence(timeout: 10),
                      "clicking first In Progress card's date did not open show.detail")
    }

    func testShowDetailTagOpensTagScreen() {
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "show_tag"
        app.launch()

        let tagButton = app.descendants(matching: .any)["show.link.tag.lore"].firstMatch
        XCTAssertTrue(tagButton.waitForExistence(timeout: 10), "show.link.tag.lore not found")
        tagButton.click()

        let tagScreen = app.descendants(matching: .any)["tag.screen"].firstMatch
        XCTAssertTrue(tagScreen.waitForExistence(timeout: 10), "tag.screen not present after clicking tag")

        let showRow = app.descendants(matching: .any)["tag.row.show.1997-11-17"].firstMatch
        XCTAssertTrue(showRow.waitForExistence(timeout: 10), "tag.row.show.1997-11-17 not present")
    }



    // Regression test for: tag-browse failed on macOS v0.105 with
    // "show.link.tag not clickable on 2024-08-14 show.detail".
    // Exercises the unresolved-catalog fallback path where `tagCatalog` is empty
    // on initial render: the badge still exposes `show.link.tag.<name>` and
    // resolves the slug lazily when clicked.
    func testShowDetailTagOpensTagScreenAsyncCatalog() {
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "show_tag_async"
        app.launch()

        let showDetail = app.descendants(matching: .any)["show.detail"].firstMatch
        XCTAssertTrue(showDetail.waitForExistence(timeout: 10), "show.detail not present")

        let tagElements = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'show.link.tag.'")
        )
        let tagButton = tagElements.element(boundBy: 0)
        XCTAssertTrue(tagButton.waitForExistence(timeout: 10), "show.link.tag.* element not found")
        XCTAssertEqual(tagButton.identifier, "show.link.tag.lore")
        tagButton.click()

        let tagScreen = app.descendants(matching: .any)["tag.screen"].firstMatch
        XCTAssertTrue(tagScreen.waitForExistence(timeout: 10), "tag.screen not present after clicking tag")

        let showRow = app.descendants(matching: .any)["tag.row.show.1997-11-17"].firstMatch
        XCTAssertTrue(showRow.waitForExistence(timeout: 10), "tag.row.show.1997-11-17 not present")
    }

    func testShowDetailLayoutStacksAtNarrowWidthAndSideBySideAtWideWidth() {
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "show_detail_layout"
        app.launch()

        let set1 = app.staticTexts["SET 1"].firstMatch
        let set2 = app.staticTexts["SET 2"].firstMatch
        let encore = app.staticTexts["ENCORE"].firstMatch

        XCTAssertTrue(set1.waitForExistence(timeout: 10), "SET 1 header not found")
        XCTAssertTrue(set2.waitForExistence(timeout: 10), "SET 2 header not found")
        XCTAssertTrue(encore.waitForExistence(timeout: 10), "ENCORE header not found")

        // Narrow width (~550 pt): sets stack vertically in one column.
        let stacked = expectation(
            for: NSPredicate { _, _ in
                set1.frame.maxY < set2.frame.minY && set2.frame.maxY < encore.frame.minY
            },
            evaluatedWith: nil
        )
        wait(for: [stacked], timeout: 5)

        // Badges and titles must stay single-line (no tall wrapped capsules).
        // A SwiftUI Text surfaces its string as the element's value, not its label.
        let jamChartBadges = app.staticTexts.matching(NSPredicate(format: "label == 'JAM CHART' OR value == 'JAM CHART'"))
        XCTAssertGreaterThan(jamChartBadges.count, 0, "Expected JAM CHART badge")
        for i in 0..<jamChartBadges.count {
            let badge = jamChartBadges.element(boundBy: i)
            XCTAssertLessThanOrEqual(badge.frame.height, 24, "JAM CHART badge wrapped vertically: \(badge.frame)")
        }

        let longTitle = app.staticTexts["Fluffhead -> Who Do? We Do! -> Clod -> Bundle of Joy"].firstMatch
        XCTAssertTrue(longTitle.exists)
        XCTAssertGreaterThan(longTitle.frame.width, 100, "Title was squeezed too narrow: \(longTitle.frame)")
        XCTAssertLessThanOrEqual(longTitle.frame.height, 30, "Title wrapped or grew tall: \(longTitle.frame)")

        // Switch to wide width (1000 pt): sets sit side by side.
        let toggle = app.buttons["uih.show_detail_layout.toggle_width"].firstMatch
        XCTAssertTrue(toggle.exists)
        toggle.click()

        let sideBySide = expectation(
            for: NSPredicate { _, _ in
                set1.frame.minX < set2.frame.minX
                    && set2.frame.minX < encore.frame.minX
                    && abs(set1.frame.minY - set2.frame.minY) < 5
                    && abs(set2.frame.minY - encore.frame.minY) < 5
            },
            evaluatedWith: nil
        )
        if XCTWaiter().wait(for: [sideBySide], timeout: 5) != .completed {
            print("SIDE_BY_SIDE set1=\(set1.frame) set2=\(set2.frame) encore=\(encore.frame)")
            print("AXDUMP:\n\(app.debugDescription)")
            XCTFail("sets did not move side by side at wide width")
        }
    }

    func testPlayerRailLongTrackTitleExposesFullTitle() {
        app.terminate()
        app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "external_rail"
        app.launch()

        let longTitleButton = app.buttons["Play long-title fixture"]
        XCTAssertTrue(longTitleButton.waitForExistence(timeout: 10))
        longTitleButton.click()

        let rail = app.descendants(matching: .any)["player.rail"].firstMatch
        XCTAssertTrue(rail.waitForExistence(timeout: 10), "player.rail not found")

        let expectedTitle = "s2t02 Brick Fields - Sweet Little Sixteen (Live at The Capitol Theatre, 1971)"
        let trackTitle = rail.descendants(matching: .any)["player.rail.track_title"].firstMatch
        XCTAssertTrue(trackTitle.waitForExistence(timeout: 10), "player.rail.track_title not found")
        let exposedTitle = (trackTitle.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? trackTitle.label
        XCTAssertEqual(exposedTitle, expectedTitle, "player.rail.track_title did not expose full title")
        XCTAssertEqual(rail.frame.width, 392, accuracy: 1, "rail is \(rail.frame.width)pt wide, not 392pt")
    }

    func testExternalSourceNowPlayingLinksToExternalSourceView() {
        for (source, expectedTitle, trackCountLabel) in [
            ("archive", "Archive fixture", "4 tracks"),
            ("m3u", "M3U fixture", "2 tracks"),
        ] {
            app.terminate()
            app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "external_rail"
            app.launchEnvironment["COUCHTOUR_UI_TEST_SOURCE"] = source
            app.launch()

            let play = app.buttons["externalsource.play"]
            XCTAssertTrue(play.waitForExistence(timeout: 10), "\(source): Play button missing")
            play.click()

            let rail = app.descendants(matching: .any)["player.rail"].firstMatch
            let railLink = rail.descendants(matching: .any)["playerbar.link.date"].firstMatch
            XCTAssertTrue(railLink.waitForExistence(timeout: 10), "\(source): playerbar.link.date missing")
            let railText = (railLink.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? railLink.label
            XCTAssertEqual(railText, expectedTitle, "\(source): rail link showed '\(railText)' instead of '\(expectedTitle)'")
            XCTAssertFalse(rail.staticTexts[trackCountLabel].exists, "\(source): track count label should not appear")
            XCTAssertFalse(rail.descendants(matching: .any)["playerbar.link.artist"].firstMatch.exists,
                           "\(source): synthetic external artist should not be linked")

            railLink.click()
            XCTAssertTrue(app.buttons["externalsource.play"].waitForExistence(timeout: 10),
                          "\(source): clicking playerbar.link.date should open ExternalSourceView")
            XCTAssertFalse(app.staticTexts["Couldn't load this show"].exists,
                           "\(source): should not show 'Couldn't load this show'")

            let expand = rail.buttons["Expand Now Playing to fill the window"].firstMatch
            XCTAssertTrue(expand.waitForExistence(timeout: 5), "\(source): Expand button missing")
            expand.click()

            let npLink = app.descendants(matching: .any)["nowplaying.link.date"].firstMatch
            XCTAssertTrue(npLink.waitForExistence(timeout: 10), "\(source): nowplaying.link.date missing")
            let npText = (npLink.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? npLink.label
            XCTAssertEqual(npText, expectedTitle, "\(source): now playing link showed '\(npText)' instead of '\(expectedTitle)'")
            XCTAssertFalse(app.descendants(matching: .any)["nowplaying.link.artist"].firstMatch.exists,
                           "\(source): synthetic external artist should not be linked in Expanded Now Playing")

            npLink.click()
            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"),
                object: npLink
            )
            XCTAssertEqual(XCTWaiter().wait(for: [dismissed], timeout: 5), .completed,
                           "\(source): clicking nowplaying.link.date should dismiss Expanded Now Playing")
            XCTAssertTrue(app.buttons["externalsource.play"].waitForExistence(timeout: 5),
                          "\(source): ExternalSourceView should be visible after dismissing sheet")
        }
    }

    func testExpandedNowPlayingLinksDismissSheet() {
        for (linkID, expectedDestination) in [
            ("nowplaying.link.date", "show.detail"),
            ("nowplaying.link.artist", "artist.screen"),
            ("nowplaying.link.venue", "venue.screen"),
        ] {
            app.terminate()
            app.launchEnvironment["COUCHTOUR_UI_TEST_SCREEN"] = "nowplaying_links"
            app.launch()

            let sheet = app.sheets.firstMatch
            XCTAssertTrue(sheet.waitForExistence(timeout: 10), "\(linkID): Expanded Now Playing sheet missing")

            let link = app.descendants(matching: .any)[linkID].firstMatch
            XCTAssertTrue(link.waitForExistence(timeout: 10), "\(linkID) missing in Expanded Now Playing")
            link.click()

            let destination = app.descendants(matching: .any)[expectedDestination].firstMatch
            XCTAssertTrue(destination.waitForExistence(timeout: 10),
                          "\(linkID): \(expectedDestination) did not appear after clicking link")

            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"),
                object: sheet
            )
            XCTAssertEqual(XCTWaiter().wait(for: [dismissed], timeout: 5), .completed,
                           "\(linkID): Expanded Now Playing sheet should dismiss after clicking link")
        }
    }

    /// Mirrors `scripts/smoke/ax-walk.swift` (`DEEP=14` from `AXWindow` at depth 0).
    private func findElementWithinAXDepth(
        in root: XCUIElement,
        identifier: String,
        prefixMatch: Bool = false,
        maxDepth: Int = 14
    ) -> XCUIElement? {
        func matches(_ id: String) -> Bool {
            id == identifier || (prefixMatch && id.hasPrefix(identifier + "."))
        }
        func walk(_ element: XCUIElement, _ depth: Int) -> XCUIElement? {
            if matches(element.identifier) {
                return element
            }
            if depth >= maxDepth {
                return nil
            }
            let children = element.children(matching: .any)
            let count = children.count
            for index in 0..<count {
                let child = children.element(boundBy: index)
                if let found = walk(child, depth + 1) {
                    return found
                }
            }
            return nil
        }
        return walk(root, 0)
    }

    @discardableResult
    private func assertWithinAXDepth(
        in window: XCUIElement,
        identifier: String,
        prefixMatch: Bool = false,
        maxDepth: Int = 14,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let query = prefixMatch
            ? app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", identifier + "."))
            : app.descendants(matching: .any).matching(identifier: identifier)
        XCTAssertTrue(
            query.firstMatch.waitForExistence(timeout: timeout),
            "\(identifier) did not appear within \(timeout)s",
            file: file,
            line: line
        )
        guard let element = findElementWithinAXDepth(
            in: window,
            identifier: identifier,
            prefixMatch: prefixMatch,
            maxDepth: maxDepth
        ) else {
            XCTFail(
                "\(identifier) was not reachable within AX depth <= \(maxDepth) from window",
                file: file,
                line: line
            )
            return query.firstMatch
        }
        return element
    }

    func testThreePaneRootViewAuditAtMinimumWidthAndBoundedAXDepth() {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "COUCHTOUR_UI_TEST_MODE")
        app.launchEnvironment["COUCHTOUR_UI_TEST_WINDOW_WIDTH"] = "1130"
        app.launchEnvironment["COUCHTOUR_UI_TEST_THREE_PANE_AUDIT"] = "1"
        app.launchEnvironment["COUCHTOUR_UI_TEST_NEXT_STOP"] = "1"
        app.launchEnvironment["COUCHTOUR_UI_TEST_IN_PROGRESS"] = "1"
        app.launchEnvironment["COUCHTOUR_UI_TEST_ARTISTS"] = "1"
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        XCTAssertEqual(window.frame.width, 1130, accuracy: 2, "window width should be 1130pt")

        // 1. HomeView: no sidebar/rail overlap, row/venue expansion, bounded AX depth.
        let sidebarNavHome = assertWithinAXDepth(in: window, identifier: "sidebar.nav.home")
        let sidebarNavArtists = assertWithinAXDepth(in: window, identifier: "sidebar.nav.artists")
        let homeScreen = assertWithinAXDepth(in: window, identifier: "home.screen")
        let nextTourStops = assertWithinAXDepth(in: window, identifier: "home.next_tour_stops")
        let playerRail = assertWithinAXDepth(in: window, identifier: "player.rail")

        XCTAssertLessThanOrEqual(sidebarNavHome.frame.maxX, homeScreen.frame.minX + 1,
                                 "sidebar.nav.home overlaps home.screen")
        XCTAssertLessThanOrEqual(sidebarNavArtists.frame.maxX, homeScreen.frame.minX + 1,
                                 "sidebar.nav.artists overlaps home.screen")
        XCTAssertLessThanOrEqual(homeScreen.frame.maxX, playerRail.frame.minX + 1,
                                 "home.screen extends past player.rail")
        XCTAssertLessThanOrEqual(nextTourStops.frame.maxX, playerRail.frame.minX + 1,
                                 "home.next_tour_stops extends past player.rail")

        _ = assertWithinAXDepth(in: window, identifier: "home.nextstop.link.artist")
        _ = assertWithinAXDepth(in: window, identifier: "home.nextstop.link.date")
        let nextStopVenue = assertWithinAXDepth(in: window, identifier: "home.nextstop.link.venue")
        XCTAssertGreaterThan(nextStopVenue.frame.width, 0,
                             "home.nextstop.link.venue collapsed to zero width")
        let nextStopChip = assertWithinAXDepth(in: window, identifier: "home.next_tour_stops.chip", prefixMatch: true)
        let trackTourButton = assertWithinAXDepth(in: window, identifier: "home.track_tour")
        XCTAssertGreaterThan(nextStopChip.frame.width, homeScreen.frame.width * 0.5,
                             "home.next_tour_stops.chip (\(nextStopChip.frame.width)pt) collapsed instead of spanning home.screen (\(homeScreen.frame.width)pt)")
        XCTAssertLessThanOrEqual(trackTourButton.frame.minX - nextStopChip.frame.maxX, 16,
                                 "home.next_tour_stops.chip (\(nextStopChip.frame.maxX)pt) did not expand to home.track_tour (\(trackTourButton.frame.minX)pt)")

        _ = assertWithinAXDepth(in: window, identifier: "home.inprogress.link.artist")
        let inProgressDate = assertWithinAXDepth(in: window, identifier: "home.inprogress.link.date")

        // 2. ShowDetailView: no overlap, set/track rows expand, bounded AX depth, start playback.
        inProgressDate.click()
        let showDetail = assertWithinAXDepth(in: window, identifier: "show.detail")
        XCTAssertGreaterThanOrEqual(showDetail.frame.minX, sidebarNavHome.frame.maxX - 1,
                                    "show.detail overlaps sidebar")
        XCTAssertLessThanOrEqual(showDetail.frame.maxX, playerRail.frame.minX + 1,
                                 "show.detail extends past player.rail")

        let set1Header = app.staticTexts["SET 1"].firstMatch
        XCTAssertTrue(set1Header.waitForExistence(timeout: 10), "SET 1 header missing")
        let set1Duration = app.staticTexts["6:00"].firstMatch
        XCTAssertTrue(set1Duration.waitForExistence(timeout: 10), "SET 1 duration missing")
        XCTAssertGreaterThan(set1Duration.frame.maxX, showDetail.frame.minX + showDetail.frame.width * 0.7,
                             "ShowDetail set column did not expand to fill center pane")

        let showPlay = assertWithinAXDepth(in: window, identifier: "show.play")
        _ = assertWithinAXDepth(in: window, identifier: "show.link.artist")
        _ = assertWithinAXDepth(in: window, identifier: "show.link.venue")
        showPlay.click()

        // 3. ExternalSourceView: navigate via sidebar.nav.library -> library.openurl -> openurl.field.
        let libraryNav = assertWithinAXDepth(in: window, identifier: "sidebar.nav.library")
        libraryNav.click()
        let openURLButton = assertWithinAXDepth(in: window, identifier: "library.openurl")
        openURLButton.click()
        let openURLField = assertWithinAXDepth(in: window, identifier: "openurl.field")
        openURLField.click()
        openURLField.typeText("https://archive.org/details/ui-test-item\r")

        let extPlay = assertWithinAXDepth(in: window, identifier: "externalsource.play")
        _ = assertWithinAXDepth(in: window, identifier: "externalsource.save")
        let extTrack = assertWithinAXDepth(in: window, identifier: "externalsource.track", prefixMatch: true)
        XCTAssertGreaterThanOrEqual(extPlay.frame.minX, sidebarNavHome.frame.maxX - 1,
                                    "ExternalSourceView overlaps sidebar")
        XCTAssertLessThanOrEqual(extTrack.frame.maxX, playerRail.frame.minX + 1,
                                 "ExternalSourceView extends past player.rail")

        // 4. ExpandedNowPlayingView sheet: bounded AX depth, clicking nowplaying.link.date dismisses sheet & navigates to show.detail.
        let expandButton = playerRail.buttons["Expand Now Playing to fill the window"].firstMatch
        XCTAssertTrue(expandButton.waitForExistence(timeout: 5), "Expand Now Playing button missing")
        XCTAssertGreaterThanOrEqual(expandButton.frame.minX, playerRail.frame.minX - 1,
                                    "Expand button starts left of player.rail")
        XCTAssertLessThanOrEqual(expandButton.frame.maxX, window.frame.maxX + 1,
                                 "Expand button extends past the window")
        // CI's 1024pt-wide display is narrower than the window, which leaves the rail off screen
        // where nothing can click it. Only then, open the sheet with the View menu's shortcut.
        let screenWidth = NSScreen.screens.first?.frame.width ?? 0
        if expandButton.frame.maxX <= screenWidth {
            expandButton.click()
        } else {
            app.typeKey("i", modifierFlags: [.command, .option])
        }

        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Expanded Now Playing sheet did not appear")
        let npDate = assertWithinAXDepth(in: window, identifier: "nowplaying.link.date")
        _ = assertWithinAXDepth(in: window, identifier: "nowplaying.link.artist")

        npDate.click()
        let dismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: sheet
        )
        XCTAssertEqual(XCTWaiter().wait(for: [dismissed], timeout: 5), .completed,
                       "Expanded Now Playing sheet should dismiss after clicking nowplaying.link.date")
        _ = assertWithinAXDepth(in: window, identifier: "show.detail")
    }
}
