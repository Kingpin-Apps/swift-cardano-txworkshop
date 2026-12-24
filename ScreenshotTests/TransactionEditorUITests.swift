import XCTest

/// A transaction opened from a file is edited in Build and built again; Build
/// starts over; a confirmed submission links to the explorer; a signing key
/// is read from its file; and a co-signer's witness is added and exported.
/// Needs "Edit Me.txworkshop" and "Needs Chain Data.txworkshop"
/// (scripts/screenshot-sample), and a `payment.skey`, in the app's Documents.
final class TransactionEditorUITests: XCTestCase {
    /// The sample's transaction, built from "Choose UTxOs".
    static let transactionID = "885c0cc0707fa360bc428ca8b99b1983638a9a2dee84fbcff5f99124abf8950a"
    /// The UTxO it spends.
    static let spent = "80e03970283fb74823f5c825f3b16c213e93058ef9d1f1603b782ea246c400cb#2"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testEditInBuildBuildsTheTransactionAgain() throws {
        let app = launch()
        open("Edit Me", in: app)

        app.tapToolbar("editInBuild", label: "Edit in Build…")
        let replace = app.buttons["Replace"].firstMatch
        if replace.waitForExistence(timeout: 3) { replace.tap() }
        // Build opens on the form read from the transaction, with what was
        // worked out again.
        let notes = app.staticTexts["Read from the transaction"].firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 10), "Edit in Build did not open Build with the import notes.")
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'taken as the change'")).firstMatch.exists,
            "The note on the change output is missing."
        )
        let spent = app.buttons["utxoChoice-\(Self.spent)"].firstMatch
        scroll(app, toReveal: spent)
        XCTAssertTrue(spent.exists, "The input the transaction spends is not in the form.")
        XCTAssertTrue(spent.label.contains("Always Use"), "The input it spends is not kept: \(spent.label)")
        save("edit-in-build-form")

        // The new form parts are there.
        let references = app.staticTexts["Reference inputs"].firstMatch
        scroll(app, toReveal: references)
        XCTAssertTrue(references.exists, "No Reference inputs section.")

        // It builds again from the form.
        let build = app.buttons["buildRecipe"].firstMatch
        scroll(app, toReveal: build)
        build.tap()
        let built = app.staticTexts["Built"].firstMatch
        scroll(app, toReveal: built)
        XCTAssertTrue(built.waitForExistence(timeout: 20), "The imported form did not build.")
        XCTAssertFalse(app.staticTexts["Fix before building"].exists, "The imported form has problems.")
        save("edit-in-build-built")
    }

    @MainActor
    func testEditWithoutChainDataPointsToChainData() throws {
        let app = launch()
        open("Needs Chain Data", in: app)
        app.tapToolbar("editInBuild", label: "Edit in Build…")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "No alert for the missing UTxOs.")
        XCTAssertTrue(
            alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", String(Self.spent.prefix(16)))).firstMatch.exists,
            "The alert does not name the missing UTxO."
        )
        save("edit-needs-chain-data")
        alert.buttons["Open Chain Data"].tap()
        XCTAssertTrue(app.navigationBars["Chain Data"].firstMatch.waitForExistence(timeout: 10), "Open Chain Data did not open Chain Data.")
    }

    @MainActor
    func testStartOverClearsTheForm() throws {
        let app = launch()
        open("Edit Me", in: app)
        app.tapToolbar("editInBuild", label: "Edit in Build…")
        // A form saved by an earlier edit is replaced, after asking.
        let replace = app.buttons["Replace"].firstMatch
        if replace.waitForExistence(timeout: 3) { replace.tap() }
        let notes = app.staticTexts["Read from the transaction"].firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 10), "Edit in Build did not open Build with the import notes.")

        let reset = app.buttons["resetRecipe"].firstMatch
        scroll(app, toReveal: reset)
        XCTAssertTrue(reset.isEnabled, "Start Over is off with a form to clear.")
        reset.tap()
        let confirm = app.buttons["Start Over"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Start Over did not ask first.")
        confirm.tap()

        sleep(1)
        XCTAssertFalse(reset.isEnabled, "Start Over is still on with nothing to clear.")
        save("start-over")
        // At the top of the form: no notes, and no input left.
        for _ in 0..<20 { drag(app, down: true); usleep(300_000) }
        sleep(1)
        XCTAssertTrue(app.staticTexts["Source addresses"].firstMatch.waitForExistence(timeout: 5), "Not at the top of the form.")
        XCTAssertFalse(notes.exists, "The import notes outlived Start Over.")
        XCTAssertFalse(app.buttons["utxoChoice-\(Self.spent)"].exists, "The form still lists the input.")
    }

    @MainActor
    func testConfirmedSubmissionLinksToTheExplorer() throws {
        let app = launch()
        open("Edit Me", in: app)
        go(to: "Sign & Submit", in: app)
        let link = app.links.containing(NSPredicate(format: "label CONTAINS %@", Self.transactionID)).firstMatch
        scroll(app, toReveal: link)
        XCTAssertTrue(link.exists, "No explorer link under the confirmed transaction.")
        XCTAssertTrue(link.label.hasPrefix("https://"), "The link does not show the URL: \(link.label)")
        save("explorer-link")
    }

    @MainActor
    func testSigningKeyFile() throws {
        let app = launch()
        open("Edit Me", in: app)
        go(to: "Sign & Submit", in: app)
        let add = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Add a Signing Key'")).firstMatch
        scroll(app, toReveal: add)
        add.tap()

        let fromFile = app.buttons["signingKeyFromFile"].firstMatch
        XCTAssertFalse(fromFile.waitForExistence(timeout: 2), "Choose File… is offered for a recovery phrase.")
        // A form's picker reads as one button: its label and its value.
        let kind = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Recovery phrase' OR label BEGINSWITH 'Kind'")).firstMatch
        XCTAssertTrue(kind.waitForExistence(timeout: 5), "No Kind picker.")
        kind.tap()
        let keyFile = app.buttons["Key file (.skey)"].firstMatch
        XCTAssertTrue(keyFile.waitForExistence(timeout: 5))
        keyFile.tap()
        XCTAssertTrue(fromFile.waitForExistence(timeout: 5), "No Choose File… for a key file.")
        // The system picker it opens runs in its own process, which a UI test
        // cannot reliably drive; reading the chosen file is
        // SigningKeyFileTests'. Here the file's contents are pasted instead.

        // A key file pasted in, a fresh one each run.
        let name = app.textFields["Name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10), "The sheet did not come back.")
        focus(name)
        name.typeText("payment")
        let contents = app.textViews["Key file contents"].firstMatch
        XCTAssertTrue(contents.waitForExistence(timeout: 5), "No field for the key file.")
        focus(contents)
        let seed = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let envelope = #"{"type": "PaymentSigningKeyShelley_ed25519", "description": "Payment Signing Key", "cborHex": "5820\#(seed)"}"#
        contents.typeText(envelope)
        // On visionOS the last characters arrive after typeText returns.
        wait(for: [expectation(for: NSPredicate(format: "value == %@", envelope), evaluatedWith: contents)], timeout: 15)
        let addButton = app.buttons["Add"].firstMatch
        XCTAssertTrue(addButton.isEnabled, "Add is off with a key file given.")
        save("signing-key-from-file")
        addButton.tap()

        // It is kept, as a key file.
        let kept = app.staticTexts["payment"].firstMatch
        scroll(app, toReveal: kept)
        XCTAssertTrue(kept.waitForExistence(timeout: 5), "The key was not added.")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'missing from the Keychain'")).firstMatch.exists)

        // Removed again, so the next run starts without it: the row's button,
        // then the dialog's. On visionOS the dialog covers the row, so its
        // button is the only one left.
        let removeButtons = app.buttons.matching(NSPredicate(format: "label == 'Remove payment'"))
        removeButtons.firstMatch.tap()
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'is deleted from the Keychain'")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5), "Removing did not ask first.")
        // iOS 27 shows the dialog as a sheet in a popover, listed before the
        // row; elsewhere the dialog's button is the last one.
        let confirm = app.sheets.buttons["Remove payment"].firstMatch
        (confirm.exists ? confirm : removeButtons.element(boundBy: removeButtons.count - 1)).tap()
        let gone = expectation(for: NSPredicate(format: "count == 0"), evaluatedWith: removeButtons)
        wait(for: [gone], timeout: 10)
    }

    /// A co-signer's witness for the sample's transaction, made with
    /// cardano-cli from a throwaway key that was deleted straight after.
    static let coSignerWitness = "825820713606ad439770dfb5d787a61c6d311f6a56da56a5478725e9dfb8d6f65ca28f5840475fb6b41838da46f4d6b99cd2f811918d5dd245ee34b6394580194a940d7b2d020341fa31b03cf40cebbdff3f0b754327d26c45ab1f1e65e9617711fd227a01"
    static let coSignerKeyHash = "d758c5e41cf5c6b9f769a5e924c304c0c0eefdb34c55eddb5304a65a"

    @MainActor
    func testWitnessExport() throws {
        let app = launch()
        open("Edit Me", in: app)
        go(to: "Sign & Submit", in: app)

        // A co-signer's witness, pasted in.
        let add = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Add a Co-signer'")).firstMatch
        scroll(app, toReveal: add)
        add.tap()
        let name = app.textFields["Who it is from"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10), "No name field in Add Witness.")
        focus(name)
        name.typeText("Bob")
        let contents = app.textViews["Witness"].firstMatch
        XCTAssertTrue(contents.waitForExistence(timeout: 5), "No field for the witness.")
        focus(contents)
        contents.typeText(Self.coSignerWitness)
        app.buttons["Add"].firstMatch.tap()

        // Its own menu: share, copy, or save as a witness file, CBOR or hex.
        let witnessMenu = app.buttons["exportWitness-\(Self.coSignerKeyHash)"].firstMatch
        scroll(app, toReveal: witnessMenu)
        XCTAssertTrue(witnessMenu.exists, "The witness was not added, or has no export menu.")
        witnessMenu.tap()
        for item in ["Share Witness…", "Copy CBOR Hex", "Witness File (.witness)", "CBOR (.cbor)", "CBOR Hex (.hex)"] {
            XCTAssertTrue(app.buttons[item].firstMatch.waitForExistence(timeout: 5), "No \(item) in the witness menu.")
        }
        save("witness-menu")
        app.buttons["Witness File (.witness)"].firstMatch.tap()
        closeSavePanel(in: app, shot: "witness-save-panel")

        // The co-signers' menu: the transaction as it is or without its
        // signatures, and every witness as one set.
        let coSigning = app.buttons["coSigningExport"].firstMatch
        scroll(app, toReveal: coSigning)
        coSigning.tap()
        for item in ["Share Transaction…", "Transaction for Co-signers (.tx)", "Unsigned Transaction (.tx)", "Copy All Witnesses as a Witness Set"] {
            XCTAssertTrue(app.buttons[item].firstMatch.waitForExistence(timeout: 5), "No \(item) in the co-signers' menu.")
        }
        save("co-signing-menu")
        app.buttons["Unsigned Transaction (.tx)"].firstMatch.tap()
        closeSavePanel(in: app, shot: "unsigned-save-panel")
    }

    // MARK: - Helpers

    /// Waits for the save panel, keeps a shot of it, and closes it without
    /// saving: iOS 27's closes with a swipe; older ones have Cancel.
    @MainActor
    private func closeSavePanel(in app: XCUIApplication, shot: String) {
        let saveButton = app.buttons["Save"].firstMatch.exists ? app.buttons["Save"].firstMatch : app.buttons["Move"].firstMatch
        XCTAssertTrue(saveButton.waitForExistence(timeout: 10) || app.navigationBars.firstMatch.waitForExistence(timeout: 2), "No save panel.")
        save(shot)
        if app.buttons["Cancel"].firstMatch.exists {
            app.buttons["Cancel"].firstMatch.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        }
        sleep(2)
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-providerOnboardingShown", "YES"]
        app.launch()
        return app
    }

    /// Opens the document `name` from the app's Documents.
    @MainActor
    private func open(_ name: String, in app: XCUIApplication) {
        // The sidebar's Overview row, or the Overview's own first heading,
        // which is what an iPhone opens on.
        let opened = app.staticTexts.matching(NSPredicate(format: "label == 'Overview' OR label == 'In short'")).firstMatch
        let document = app.staticTexts[name].firstMatch
        // The document browser takes a while to come up after launch; on
        // visionOS it has no Browse tab, and may open on the folder itself.
        let browser = NSPredicate(format: "exists == true")
        _ = XCTWaiter.wait(for: [
            expectation(for: browser, evaluatedWith: app.buttons["Browse"].firstMatch),
        ], timeout: 30)
        // A tap on a folder in Files can be lost: go through again.
        for _ in 0..<2 where !document.waitForExistence(timeout: 3) {
            browse(to: document, through: ["Browse", "On My Apple Vision Pro", "On My iPhone", "On My iPad", "TxWorkshop"], in: app)
        }
        XCTAssertTrue(document.waitForExistence(timeout: 10), "\(name) is not in the app's Documents.")
        // On visionOS Files takes a tap on the document's cell, not one at an
        // offset from its name.
        let cell = app.cells.containing(.staticText, identifier: name).firstMatch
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

    /// Scrolls the detail pane, the widest list, by a swipe on it: visionOS
    /// rejects app-wide swipes ("invalid scene ID") but takes one on an
    /// element. `down` moves the content down, toward its top.
    @MainActor
    private func drag(_ app: XCUIApplication, down: Bool) {
        let lists = app.collectionViews.allElementsBoundByIndex.filter(\.exists)
        guard let pane = lists.max(by: { $0.frame.width < $1.frame.width }) else { return }
        down ? pane.swipeDown() : pane.swipeUp()
    }

    /// Taps `field` until it has the keyboard, as it may not while a sheet
    /// above it is still closing.
    @MainActor
    private func focus(_ field: XCUIElement) {
        for _ in 0..<5 where !((field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false) {
            field.tap()
            sleep(1)
        }
    }

    /// Taps through the browser's places, in order, until `target` shows.
    @MainActor
    private func browse(to target: XCUIElement, through places: [String], in app: XCUIApplication) {
        for place in places where !target.waitForExistence(timeout: 2) {
            // The app's own folder shares its name with other text on screen:
            // tap the folder's cell, not the first label that matches.
            let cell = app.cells.containing(.staticText, identifier: place).firstMatch
            let item = app.buttons[place].exists ? app.buttons[place].firstMatch
                : cell.exists ? cell : app.staticTexts[place].firstMatch
            if item.waitForExistence(timeout: 3) { item.tap(); sleep(2) }
        }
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
        // A short window lays out only the sidebar rows near the top: drag
        // the sidebar up from its last laid-out row until the section shows.
        for _ in 0..<4 where !row().waitForExistence(timeout: 2) {
            let lists = app.collectionViews.allElementsBoundByIndex.filter(\.exists)
            guard lists.count > 1, let sidebar = lists.min(by: { $0.frame.width < $1.frame.width }) else { break }
            sidebar.swipeUp()
            sleep(1)
        }
        XCTAssertTrue(row().waitForExistence(timeout: 5), "No \(section) in the sidebar.")
        row().tap()
        sleep(1)
    }

    @MainActor
    private func scroll(_ app: XCUIApplication, toReveal element: XCUIElement, upwards: Bool = false) {
        func clear() -> Bool {
            guard element.waitForExistence(timeout: 1), element.isHittable else { return false }
            // Below the toolbar and on screen; the foot of a form may not
            // scroll any higher.
            let screen = app.frame.height
            return element.frame.minY > screen * 0.12 && element.frame.maxY < screen * 0.97
        }
        // A second after each swipe, so the list has stopped moving.
        for _ in 0..<15 where !clear() {
            let above = element.exists && element.frame.maxY < app.frame.height * 0.12
            drag(app, down: above || upwards)
            sleep(1)
        }
        for _ in 0..<30 where !clear() {
            drag(app, down: !upwards)
            sleep(1)
        }
    }

    @MainActor
    private func save(_ name: String) {
        let folder = ProcessInfo.processInfo.environment["UITEST_SCREENSHOTS"] ?? NSTemporaryDirectory()
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
