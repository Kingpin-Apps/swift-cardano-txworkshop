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

    /// Opens the document `name` from the app's Documents.
    @MainActor
    func openDocument(_ name: String, in test: XCTestCase) {
        // The sidebar's Overview row, or the Overview's own first heading,
        // which is what an iPhone opens on.
        let opened = staticTexts.matching(NSPredicate(format: "label == 'Overview' OR label == 'In short'")).firstMatch
        let document = staticTexts[name].firstMatch
        // The document browser takes a while to come up after launch; on
        // visionOS it has no Browse tab, and may open on the folder itself.
        let browser = NSPredicate(format: "exists == true")
        _ = XCTWaiter.wait(for: [
            test.expectation(for: browser, evaluatedWith: buttons["Browse"].firstMatch),
        ], timeout: 30)
        // A tap on a folder in Files can be lost: go through again.
        for _ in 0..<2 where !document.waitForExistence(timeout: 3) {
            // An iPad's browser opens in the app's own folder and keeps the
            // other places in its sidebar.
            browse(to: document, through: UIDevice.current.userInterfaceIdiom == .pad
                ? ["Browse", "Toggle sidebar", "On My iPad", "TxWorkshop"]
                : ["Browse", "On My Apple Vision Pro", "On My iPhone", "TxWorkshop"])
        }
        XCTAssertTrue(document.waitForExistence(timeout: 10), "\(name) is not in the app's Documents.")
        // On visionOS Files takes a tap on the document's cell, not one at an
        // offset from its name.
        let cell = cells.containing(.staticText, identifier: name).firstMatch
        if UIDevice.current.userInterfaceIdiom == .vision, cell.exists {
            cell.tap()
            XCTAssertTrue(opened.waitForExistence(timeout: 20), "\(name) did not open.")
            sleep(2)
            return
        }
        // The name renames; the icon above it opens. How far above depends
        // on the platform, so each try waits for the document to show.
        for offset in [-60.0, -35.0, -20.0] where !opened.waitForExistence(timeout: offset == -60 ? 0 : 10) {
            guard document.exists else { break }
            document.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: offset)).tap()
        }
        XCTAssertTrue(opened.waitForExistence(timeout: 10), "\(name) did not open.")
        sleep(2)
    }

    /// Taps through the browser's places, in order, until `target` shows.
    @MainActor
    private func browse(to target: XCUIElement, through places: [String]) {
        for place in places where !target.waitForExistence(timeout: 2) {
            // The app's own folder shares its name with other text on screen:
            // tap the folder's cell, not the first label that matches.
            let cell = cells.containing(.staticText, identifier: place).firstMatch
            let item = buttons[place].exists ? buttons[place].firstMatch
                : cell.exists ? cell : staticTexts[place].firstMatch
            if item.waitForExistence(timeout: 3) { item.tap(); sleep(2) }
        }
    }

    /// Drags the form until `element`, already laid out, is mid-screen. A
    /// slow drag that ends held does not coast, where a swipe can pass it.
    @MainActor
    func dragToMiddle(_ element: XCUIElement) {
        let distance = max(-0.4, min(0.4, element.frame.midY / frame.height - 0.5))
        let start = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 + distance / 2))
        let end = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 - distance / 2))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    /// Types into `field` and waits until it holds all of it: on visionOS the
    /// last characters arrive after `typeText` returns.
    @MainActor
    func type(_ text: String, into field: XCUIElement, in test: XCTestCase) {
        field.typeText(text)
        test.wait(for: [test.expectation(for: NSPredicate(format: "value == %@", text), evaluatedWith: field)], timeout: 15)
    }
}
