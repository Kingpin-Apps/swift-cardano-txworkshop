import XCTest

/// The iCloud sync switch in the provider set-up starts off, and turns on and off.
final class SyncToggleTests: XCTestCase {
    @MainActor
    func testSyncSwitch() throws {
        let app = XCUIApplication()
        // As on a fresh install, whatever earlier runs left: the set-up is
        // offered once, and sync starts off.
        app.launchArguments += ["-providerOnboardingShown", "NO", "-syncSettingsWithICloud", "NO"]
        app.launch()
        let sync = app.switches["syncWithICloud"].firstMatch
        app.newDocument(until: sync)
        XCTAssertTrue(sync.exists, "No sync switch in the set-up.")
        // A minimum width meant for the Mac once pushed the sheet off an iPhone.
        let skip = app.buttons["Skip for Now"].firstMatch
        XCTAssertTrue(skip.exists, "No Skip for Now in the set-up.")
        XCTAssertGreaterThanOrEqual(skip.frame.minX, 0, "The set-up is cut off at the left edge.")
        XCTAssertLessThanOrEqual(sync.frame.maxX, app.frame.maxX, "The set-up is cut off at the right edge.")
        XCTAssertEqual(sync.value as? String, "0", "Sync should be off until turned on.")
        sync.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(sync.value as? String, "1", "The switch did not turn on.")
        sync.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(sync.value as? String, "0", "The switch did not turn back off.")
    }
}
