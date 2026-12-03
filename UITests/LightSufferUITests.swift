import XCTest

final class LightSufferUITests: XCTestCase {
    private var app: XCUIApplication!
    private let renderTimeout: TimeInterval = 120

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        app = XCUIApplication()
    }

    override func tearDownWithError() throws {
        app.terminate()
        app = nil
        try super.tearDownWithError()
    }

    func testLaunchShowsEmptyStateAndPhotoPicker() {
        app.launch()

        require(element("empty-state"))
        require(app.buttons["choose-photo"].firstMatch)
        XCTAssertFalse(element("preview.image").exists)
    }

    func testInjectedImageRendersFilmChangesAndPreviewGestures() {
        launchWithTestImage()

        // Ektar is the first catalogue entry, so it remains reachable even on
        // a narrow phone without depending on a localized display name.
        let ektar = element("film.stock.kodak_ektar_100")
        require(ektar).tap()

        let selectedEktar = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ AND value == %@",
                "film.stock.kodak_ektar_100", "Selected"
            )
        ).firstMatch
        require(selectedEktar)
        require(renderedPreview, timeout: renderTimeout)

        let preview = require(element("preview.image"))
        preview.doubleTap()
        let zoomedPreview = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ AND value CONTAINS %@",
                "preview.image", "200 percent zoom"
            )
        ).firstMatch
        require(zoomedPreview, timeout: 10)

        // The app's compare gesture begins after 350 ms. Use the generic
        // preview query because its value intentionally says Original photo
        // for the duration of the hold.
        preview.press(forDuration: 0.7)
        require(element("preview.image"))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testSheetsAndTIFFShare() {
        launchWithTestImage()
        require(element("film-picker"))
        require(element("export.panel"))

        // Adjustments is the basic film/input panel. Open and dismiss it once
        // before exercising the nested advanced panel.
        openAdjustments()
        require(element("adjustments.sheet"))
        require(element("adjustments.close")).tap()
        XCTAssert(element("adjustments.close").waitForNonExistence(timeout: 5))

        openAdjustments()
        let advancedButton = element("open-advanced-parameters")
        // The advanced row is below the physical controls on smaller phones.
        for _ in 0..<10 {
            if advancedButton.isHittable { break }
            app.swipeUp()
        }
        require(advancedButton).tap()
        require(element("advanced.panel"))
        require(element("advanced.close")).tap()
        XCTAssert(element("advanced.close").waitForNonExistence(timeout: 5))
        require(element("adjustments.close")).tap()
        XCTAssert(element("adjustments.close").waitForNonExistence(timeout: 5))

        // TIFF uses the real 16-bit export path. Share writes an app-owned
        // temporary file and must not invoke Photos or its permission prompt.
        require(element("export-format")).tap()
        // Menu items are buttons only while the menu is open. Prefer the
        // stable item identifier, but support Simulator releases that expose
        // only the item's display name. This matches ExportFormat.tiff.displayName
        // without adding a package-module dependency to the UI-test target.
        let tiffDisplayName = "TIFF"
        let tiffItem = element("export.format.tiff")
        if tiffItem.waitForExistence(timeout: 5) {
            tiffItem.tap()
        } else {
            require(app.buttons[tiffDisplayName].firstMatch).tap()
        }
        let selectedTIFF = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ AND label CONTAINS %@",
                "export-format", tiffDisplayName
            )
        ).firstMatch
        require(selectedTIFF)
        require(element("export.share")).tap()

        let shareSheet = require(activitySheet, timeout: renderTimeout)
        dismissShareSheet(shareSheet)
        XCTAssert(activitySheet.waitForNonExistence(timeout: 10))
        require(element("export.panel"))
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - Launch and accessibility queries

    private func launchWithTestImage() {
        app.launchArguments = ["-UITestImage"]
        app.launch()
        require(renderedPreview, timeout: renderTimeout)
        require(element("preview.image"))
    }

    private var renderedPreview: XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ AND value BEGINSWITH %@",
                "preview.image", "Film grade ready"
            )
        ).firstMatch
    }

    private var activitySheet: XCUIElement {
        // The first identifier is set on UIActivityViewController by the app.
        // ActivityListView is a fallback for Simulator releases that expose
        // only the system's inner activity list to the accessibility tree.
        app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ OR identifier == %@",
                "export.share.sheet", "ActivityListView"
            )
        ).firstMatch
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    @discardableResult
    private func require(
        _ element: XCUIElement,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        XCTAssert(
            element.waitForExistence(timeout: timeout),
            "Expected \(element) to exist",
            file: file,
            line: line
        )
        return element
    }

    private func openAdjustments() {
        require(element("open-adjustments")).tap()
        require(element("adjustments.sheet"))
    }

    // MARK: - System share sheet

    private func dismissShareSheet(_ shareSheet: XCUIElement) {
        for title in ["Close", "Cancel"] {
            let button = app.buttons[title].firstMatch
            if button.waitForExistence(timeout: 2) {
                button.tap()
                return
            }
        }

        // Some OS releases expose no Close/Cancel button. Dismiss the system
        // sheet with its standard downward swipe instead of leaving the test
        // blocked by a modal controller.
        let sheet = app.sheets.firstMatch
        let container = sheet.exists ? sheet : shareSheet
        let start = container.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)
        )
        let end = container.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)
        )
        start.press(forDuration: 0.1, thenDragTo: end)
    }
}
