import XCTest
@testable import LightSufferPreview

final class PreviewZoomGeometryTests: XCTestCase {
    private let landscapeImage = PreviewSize(width: 4000, height: 3000)
    private let squareViewport = PreviewZoomSize(width: 400, height: 400)

    func testScaleIsClampedToFitThroughEightX() {
        XCTAssertEqual(PreviewZoomGeometry.clampedScale(0), 1)
        XCTAssertEqual(PreviewZoomGeometry.clampedScale(0.99), 1)
        XCTAssertEqual(PreviewZoomGeometry.clampedScale(1), 1)
        XCTAssertEqual(PreviewZoomGeometry.clampedScale(2.5), 2.5)
        XCTAssertEqual(PreviewZoomGeometry.clampedScale(8), 8)
        XCTAssertEqual(PreviewZoomGeometry.clampedScale(100), 8)
    }

    func testAspectFitIncludesHorizontalAndVerticalLetterboxing() {
        assertRect(
            PreviewZoomGeometry.aspectFitRect(
                imageSize: landscapeImage, viewportSize: squareViewport
            ),
            PreviewZoomRect(x: 0, y: 50, width: 400, height: 300)
        )
        assertRect(
            PreviewZoomGeometry.aspectFitRect(
                imageSize: PreviewSize(width: 3000, height: 4000),
                viewportSize: PreviewZoomSize(width: 400, height: 400)
            ),
            PreviewZoomRect(x: 50, y: 0, width: 300, height: 400)
        )
    }

    func testPanLimitsKeepEveryScaledEdgeOutsideTheViewport() {
        let scaleOne = PreviewZoomGeometry.clampedOffset(
            PreviewZoomOffset(x: 100, y: -100), scale: 1,
            imageSize: landscapeImage, viewportSize: squareViewport
        )
        XCTAssertEqual(scaleOne, .zero)

        let scaleTwo = PreviewZoomGeometry.clampedOffset(
            PreviewZoomOffset(x: 1000, y: -1000), scale: 2,
            imageSize: landscapeImage, viewportSize: squareViewport
        )
        XCTAssertEqual(scaleTwo, PreviewZoomOffset(x: 200, y: -100))

        // At 2x the portrait image still fits horizontally, so that axis is
        // centred while the vertical axis can pan to its exact edge.
        let portrait = PreviewZoomGeometry.clampedOffset(
            PreviewZoomOffset(x: 100, y: 1000), scale: 2,
            imageSize: PreviewSize(width: 1000, height: 4000),
            viewportSize: PreviewZoomSize(width: 400, height: 400)
        )
        XCTAssertEqual(portrait, PreviewZoomOffset(x: 0, y: 200))
    }

    func testCentredCropAccountsForAspectFitLetterboxing() throws {
        let crop = try XCTUnwrap(
            PreviewZoomGeometry.sourceCropRect(
                transform: PreviewZoomTransform(scale: 2),
                imageSize: landscapeImage,
                sourceSize: landscapeImage,
                viewportSize: squareViewport
            )
        )
        assertRect(crop, PreviewZoomRect(x: 1000, y: 500, width: 2000, height: 2000))
    }

    func testPanningToEitherCornerMapsToTheSourceEdges() throws {
        let topLeft = try XCTUnwrap(
            PreviewZoomGeometry.sourceCropRect(
                transform: PreviewZoomTransform(
                    scale: 2, offset: PreviewZoomOffset(x: 200, y: 100)
                ),
                imageSize: landscapeImage,
                sourceSize: landscapeImage,
                viewportSize: squareViewport
            )
        )
        assertRect(topLeft, PreviewZoomRect(x: 0, y: 0, width: 2000, height: 2000))

        let bottomRight = try XCTUnwrap(
            PreviewZoomGeometry.sourceCropRect(
                transform: PreviewZoomTransform(
                    scale: 2, offset: PreviewZoomOffset(x: -200, y: -100)
                ),
                imageSize: landscapeImage,
                sourceSize: landscapeImage,
                viewportSize: squareViewport
            )
        )
        assertRect(
            bottomRight,
            PreviewZoomRect(x: 2000, y: 1000, width: 2000, height: 2000)
        )
    }

    func testSourceCropAndViewRectRoundTripWithPanAndLetterboxing() throws {
        let transform = PreviewZoomGeometry.clamped(
            PreviewZoomTransform(scale: 3.25, offset: PreviewZoomOffset(x: 120, y: -75)),
            imageSize: landscapeImage,
            viewportSize: squareViewport
        )
        let source = try XCTUnwrap(
            PreviewZoomGeometry.sourceCropRect(
                transform: transform,
                imageSize: landscapeImage,
                sourceSize: landscapeImage,
                viewportSize: squareViewport
            )
        )
        let view = PreviewZoomGeometry.viewRect(
            forSourceRect: source,
            transform: transform,
            imageSize: landscapeImage,
            sourceSize: landscapeImage,
            viewportSize: squareViewport
        )
        assertRect(view, PreviewZoomRect(x: 0, y: 0, width: 400, height: 400))

        let roundTrip = PreviewZoomGeometry.sourceRect(
            forViewRect: view,
            transform: transform,
            imageSize: landscapeImage,
            sourceSize: landscapeImage,
            viewportSize: squareViewport
        )
        assertRect(roundTrip, source)
    }

    func testFitRoundTripIncludesTheWholeSourceWithoutLetterboxPixels() throws {
        let crop = try XCTUnwrap(
            PreviewZoomGeometry.sourceCropRect(
                transform: .fit,
                imageSize: landscapeImage,
                sourceSize: landscapeImage,
                viewportSize: squareViewport
            )
        )
        assertRect(crop, PreviewZoomRect(x: 0, y: 0, width: 4000, height: 3000))
        let view = PreviewZoomGeometry.viewRect(
            forSourceRect: crop,
            transform: .fit,
            imageSize: landscapeImage,
            sourceSize: landscapeImage,
            viewportSize: squareViewport
        )
        assertRect(view, PreviewZoomRect(x: 0, y: 50, width: 400, height: 300))
    }

    func testDoubleTapZoomsAroundTapAndSecondTapRestoresFit() {
        let tap = PreviewZoomPoint(x: 120, y: 170)
        let zoomed = PreviewZoomGeometry.doubleTapTransform(
            from: .fit,
            at: tap,
            imageSize: landscapeImage,
            viewportSize: squareViewport
        )
        XCTAssertEqual(zoomed.scale, 2)

        let fitted = PreviewZoomGeometry.displayedRect(
            for: .fit, imageSize: landscapeImage, viewportSize: squareViewport
        )
        let displayed = PreviewZoomGeometry.displayedRect(
            for: zoomed, imageSize: landscapeImage, viewportSize: squareViewport
        )
        let u = (tap.x - fitted.x) / fitted.width
        let v = (tap.y - fitted.y) / fitted.height
        XCTAssertEqual(displayed.x + u * displayed.width, tap.x, accuracy: 1e-9)
        XCTAssertEqual(displayed.y + v * displayed.height, tap.y, accuracy: 1e-9)

        XCTAssertEqual(
            PreviewZoomGeometry.doubleTapTransform(
                from: zoomed,
                at: tap,
                imageSize: landscapeImage,
                viewportSize: squareViewport
            ),
            .fit
        )
    }

    func testPinchAnchorIsStableAndScaleClampAlsoClampsPan() {
        let anchor = PreviewZoomPoint(x: 200, y: 200)
        let start = PreviewZoomTransform(
            scale: 2, offset: PreviewZoomOffset(x: 50, y: 25)
        )
        let before = PreviewZoomGeometry.displayedRect(
            for: start, imageSize: landscapeImage, viewportSize: squareViewport
        )
        let after = PreviewZoomGeometry.magnified(
            from: start,
            by: 1.25,
            anchor: anchor,
            imageSize: landscapeImage,
            viewportSize: squareViewport
        )
        XCTAssertEqual(after.scale, 2.5)
        let afterRect = PreviewZoomGeometry.displayedRect(
            for: after, imageSize: landscapeImage, viewportSize: squareViewport
        )
        let u = (anchor.x - before.x) / before.width
        let v = (anchor.y - before.y) / before.height
        XCTAssertEqual(afterRect.x + u * afterRect.width, anchor.x, accuracy: 1e-9)
        XCTAssertEqual(afterRect.y + v * afterRect.height, anchor.y, accuracy: 1e-9)

        let maximum = PreviewZoomGeometry.magnified(
            from: start,
            by: 100,
            anchor: anchor,
            imageSize: landscapeImage,
            viewportSize: squareViewport
        )
        XCTAssertEqual(maximum.scale, 8)
        XCTAssertLessThanOrEqual(abs(maximum.offset.x), 1400 + 1e-9)
        XCTAssertLessThanOrEqual(abs(maximum.offset.y), 1000 + 1e-9)
    }

    func testDetailPlanUsesVisibleSourceAndDevicePixelDensity() throws {
        let transform = PreviewZoomTransform(scale: 2)
        let plan = try XCTUnwrap(
            PreviewZoomGeometry.detailPlan(
                transform: transform,
                imageSize: PreviewSize(width: 1280, height: 960),
                sourceSize: landscapeImage,
                viewportSize: squareViewport,
                displayScale: 3
            )
        )
        XCTAssertEqual(plan.sourceCrop, PreviewZoomPixelRect(x: 1000, y: 500, width: 2000, height: 2000))
        XCTAssertEqual(plan.targetSize, PreviewSize(width: 1200, height: 1200))
        XCTAssertEqual(plan.referenceSize, PreviewSize(width: 2400, height: 1800))

        let overlay = PreviewZoomGeometry.viewRect(
            forSourceRect: plan.sourceCrop.continuous,
            transform: plan.transform,
            imageSize: plan.imageSize,
            sourceSize: plan.sourceSize,
            viewportSize: plan.viewportSize
        )
        assertRect(overlay, PreviewZoomRect(x: 0, y: 0, width: 400, height: 400))
    }

    func testDetailPlanCapsLongEdgeAndKeepsIntegerCropInBounds() throws {
        let plan = try XCTUnwrap(
            PreviewZoomGeometry.detailPlan(
                transform: PreviewZoomTransform(
                    scale: 8, offset: PreviewZoomOffset(x: 10_000, y: -10_000)
                ),
                imageSize: PreviewSize(width: 1280, height: 960),
                sourceSize: landscapeImage,
                viewportSize: PreviewZoomSize(width: 800, height: 800),
                displayScale: 3
            )
        )
        XCTAssertEqual(max(plan.targetSize.width, plan.targetSize.height), 2048)
        XCTAssertGreaterThan(plan.sourceCrop.width, 0)
        XCTAssertGreaterThan(plan.sourceCrop.height, 0)
        XCTAssertGreaterThanOrEqual(plan.sourceCrop.x, 0)
        XCTAssertGreaterThanOrEqual(plan.sourceCrop.y, 0)
        XCTAssertLessThanOrEqual(plan.sourceCrop.maxX, landscapeImage.width)
        XCTAssertLessThanOrEqual(plan.sourceCrop.maxY, landscapeImage.height)
        XCTAssertGreaterThanOrEqual(plan.referenceSize.width, plan.targetSize.width)
        XCTAssertGreaterThanOrEqual(plan.referenceSize.height, plan.targetSize.height)
    }

    private func assertRect(
        _ actual: PreviewZoomRect,
        _ expected: PreviewZoomRect,
        accuracy: Double = 1e-9,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(actual.x, expected.x, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.y, expected.y, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, accuracy: accuracy, file: file, line: line)
    }
}
