import XCTest

// MARK: - DownloadsPlaybackUITests
//
// Verifies Downloads is its own tab and that
// the empty state is shown when no videos have been downloaded.
//
// A full playback test (tap row → player opens) requires an actual download,
// which is performed by VideoDownloadUITests. The test here validates the
// screen structure only, exercising DownloadsView.
//
// Launch args: --uitesting

final class DownloadsPlaybackUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["--uitesting", "--uitesting-reset-downloads"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    // MARK: - Tests

    /// Downloads is its own tab in the tab bar.
    func testDownloadsTabExists() throws {
        XCTAssertTrue(
            app.tabBars.buttons["Downloads"].waitForExistence(timeout: 5),
            "'Downloads' must be present in the tab bar"
        )
    }

    /// Opening the Downloads tab shows the empty state or a list without crashing.
    func testDownloadsTabDoesNotCrash() throws {
        UITestHelpers.tapTab(named: "Downloads", in: app)
        XCTAssertTrue(
            app.descendants(matching: .any)["downloads.emptyState"].waitForExistence(timeout: 5)
                || app.descendants(matching: .any)
                    .matching(NSPredicate(format: "identifier BEGINSWITH 'downloads.videoRow.'"))
                    .firstMatch.waitForExistence(timeout: 2),
            "Downloads tab must show either an empty state or a video list"
        )
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - Helpers

    private func captureAndSkip(_ message: String, in app: XCUIApplication) throws -> Never {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.lifetime = .keepAlways
        add(attachment)
        throw XCTSkip(message)
    }
}

/// Uses real tabs, search and player routing with deterministic fixture inputs.
/// The fixture is not a process-wide network firewall.
final class SmokeFixtureUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-smoke-fixture", "--uitesting-reset-settings"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
    }

    func testSearchResultRoutesToLocalPlayer() {
        UITestHelpers.tapTab(named: "Search", in: app)
        let search = app.textFields["search.bar"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("fixture\n")
        let result = app.staticTexts["Smoke fixture video"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
        XCTAssertTrue(app.staticTexts["player.titleLabel"].waitForExistence(timeout: 10))
    }

    func testDownloadRowRoutesToLocalPlayer() {
        UITestHelpers.tapTab(named: "Downloads", in: app)
        let row = app.buttons["downloads.videoRow.smoke-local-video"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.staticTexts["player.titleLabel"].waitForExistence(timeout: 10))
    }
}
