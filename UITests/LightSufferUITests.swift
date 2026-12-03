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
        XCTAssertTrue(activitySheet.waitForNonExistence(timeout: 15))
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
        // Resolve UIKit's actual activity list. The export.share.sheet
        // SwiftUI wrapper can outlive it while a presentation is dismissed.
        app.descendants(matching: .any)["ActivityListView"].firstMatch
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
        let closeControlNames = ["Close", "Cancel", "close", "xmark"]
        let closeControlPredicate = NSPredicate(
            format: "label IN %@ OR identifier IN %@",
            argumentArray: [closeControlNames, closeControlNames]
        )
        let closeButtonQueries = [
            app.buttons.matching(closeControlPredicate),
            app.otherElements["ActivityListView"].buttons.matching(closeControlPredicate),
            app.navigationBars.buttons.matching(closeControlPredicate)
        ]

        // Prefer a control in the activity list or its navigation bar when it
        // is already exposed. The app-wide query also finds those descendants
        // and supplies the single five-second wait for slower OS releases.
        let nestedCloseButton = closeButtonQueries.dropFirst()
            .map { $0.firstMatch }
            .first { $0.exists && $0.isHittable }
        let appCloseButton = closeButtonQueries[0].firstMatch
        let closeButton = nestedCloseButton
            ?? (appCloseButton.waitForExistence(timeout: 5) ? appCloseButton : nil)
        if let closeButton, closeButton.isHittable {
            closeButton.tap()
            if activitySheet.waitForNonExistence(timeout: 3) { return }
        }

        // Some OS releases expose no hittable close control. Use the standard
        // sheet dismissal gesture, then the dimmed region above the sheet.
        guard activitySheet.exists else { return }
        let sheet = app.sheets.firstMatch
        let container = sheet.exists ? sheet : shareSheet
        container.swipeDown(velocity: .fast)
        if activitySheet.waitForNonExistence(timeout: 3) { return }

        app.windows.firstMatch.coordinate(
            withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)
        ).tap()
        _ = activitySheet.waitForNonExistence(timeout: 3)
    }
}
