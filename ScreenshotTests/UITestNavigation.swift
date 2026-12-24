import XCTest

extension XCUIApplication {
    /// Taps a toolbar button, from the overflow menu when it is there; a
    /// menu item keeps its label, not its identifier.
    @MainActor
    func tapToolbar(_ identifier: String, label: String) {
        let button = buttons[identifier].firstMatch
        if button.waitForExistence(timeout: 3) && button.isHittable {
            button.tap()
            return
        }
        let more = navigationBars.buttons["More"].exists ? navigationBars.buttons["More"].firstMatch : buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5), "No \(identifier), nor a More menu.")
        more.tap()
        let item = buttons[label].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "No \(label) in the toolbar's menu.")
        item.tap()
    }

    /// Creates a document from the launch screen, until `opened` shows.
    @MainActor
    func newDocument(until opened: XCUIElement) {
        // The document browser covers a second, hidden button with the same
        // label, which can be the first match: tap the launch screen's own,
        // the wide one. The screen can miss a tap while it settles.
        let new = buttons.matching(NSPredicate(format: "label == 'New Transaction'"))
        for _ in 0..<3 where !opened.exists {
            guard new.firstMatch.waitForExistence(timeout: 20) else { return }
            new.allElementsBoundByIndex.max { $0.frame.width < $1.frame.width }?.tap()
            _ = opened.waitForExistence(timeout: 10)
        }
    }
}
