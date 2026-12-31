import XCTest

/// Overview's Export & Share menu offers the text envelope and the reports,
/// and Replace Transaction offers paste, a file, or a fetch. Needs "Export
/// Sample.txworkshop" (a copy of scripts/screenshot-sample's Minswap Batch) in
/// the app's Documents.
final class ExportReplaceUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testExportMenuAndReplaceSheet() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-providerOnboardingShown", "YES"]
        app.launch()
        app.openDocument("Export Sample", in: self)

        let menu = app.buttons["exportShare"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "No Export & Share menu.")
        menu.tap()
        for item in ["Share Transaction…", "Text Envelope (.tx)", "JSON Report", "Markdown Report", "PDF Report"] {
            XCTAssertTrue(app.buttons[item].firstMatch.waitForExistence(timeout: 5), "No \(item) in the menu.")
        }
        save("export-share-menu")

        // Text Envelope opens the save panel.
        app.buttons["Text Envelope (.tx)"].firstMatch.tap()
        let saveButton = app.buttons["Save"].firstMatch.exists ? app.buttons["Save"].firstMatch : app.buttons["Move"].firstMatch
        XCTAssertTrue(saveButton.waitForExistence(timeout: 10) || app.navigationBars.firstMatch.waitForExistence(timeout: 2), "No save panel.")
        save("export-envelope-panel")
        // iOS 27's save panel closes with a swipe; older ones have Cancel.
        if app.buttons["Cancel"].firstMatch.exists {
            app.buttons["Cancel"].firstMatch.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        }
        sleep(2)

        // On iPhone, Replace Transaction is in the toolbar's More menu.
        app.tapToolbar("replaceTransaction", label: "Replace Transaction…")
        XCTAssertTrue(app.staticTexts["Replace Transaction"].firstMatch.waitForExistence(timeout: 10), "The sheet never opened.")
        XCTAssertTrue(app.buttons["Open from File…"].firstMatch.exists, "No Open from File in the sheet.")
        XCTAssertTrue(app.staticTexts["PASTE A TRANSACTION"].firstMatch.exists || app.staticTexts["Paste a transaction"].firstMatch.exists, "No paste section.")
        save("replace-transaction-sheet")

        // The same buttons are on every section, not only Overview.
        app.buttons["Close"].firstMatch.tap()
        go(to: "Validate", in: app)
        XCTAssertTrue(app.buttons["exportShare"].firstMatch.waitForExistence(timeout: 10), "No Export & Share on Validate.")
        save("validate-toolbar")
        app.tapToolbar("replaceTransaction", label: "Replace Transaction…")
        XCTAssertTrue(app.staticTexts["Replace Transaction"].firstMatch.waitForExistence(timeout: 10), "No Replace Transaction on Validate.")
        app.buttons["Close"].firstMatch.tap()
    }

    @MainActor
    private func go(to section: String, in app: XCUIApplication) {
        func row() -> XCUIElement {
            let button = app.buttons[section].firstMatch
            return button.isHittable ? button : app.staticTexts[section].firstMatch
        }
        if !row().exists, UIDevice.current.userInterfaceIdiom == .phone {
            app.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertTrue(row().waitForExistence(timeout: 5), "No \(section) in the sidebar.")
        row().tap()
    }

    @MainActor
    private func save(_ name: String) {
        let folder = ProcessInfo.processInfo.environment["UITEST_SCREENSHOTS"] ?? NSTemporaryDirectory()
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
