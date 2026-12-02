//
//  PreviewZoomGeometry.swift
//  light suffer胶片 — platform-neutral preview zoom geometry
//

import Foundation

/// A size in SwiftUI view points. Keeping this separate from `PreviewSize`
/// makes the distinction between view geometry and integer image pixels explicit.
public struct PreviewZoomSize: Equatable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct PreviewZoomPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct PreviewZoomOffset: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double = 0, y: Double = 0) {
        self.x = x
        self.y = y
    }

    public static let zero = PreviewZoomOffset()
}

/// A top-left-origin rectangle in view points or in EXIF-upright source pixels.
public struct PreviewZoomRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
}

/// An integer, top-left-origin crop of the EXIF-upright original source.
public struct PreviewZoomPixelRect: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Int { x + width }
    public var maxY: Int { y + height }

    public var continuous: PreviewZoomRect {
        PreviewZoomRect(
            x: Double(x), y: Double(y),
            width: Double(width), height: Double(height)
        )
    }
}

/// The complete transform of the preview. Offset is expressed in view points
/// after scaling; the fitted image is centred in the viewport before offsetting.
public struct PreviewZoomTransform: Equatable, Sendable {
    public var scale: Double
    public var offset: PreviewZoomOffset

    public init(
        scale: Double = PreviewZoomGeometry.minimumScale,
        offset: PreviewZoomOffset = .zero
    ) {
        self.scale = scale
        self.offset = offset
    }

    public static let fit = PreviewZoomTransform()
}

/// Everything needed to decode, render and place one high-detail visible crop.
/// `referenceSize` is the virtual whole-frame size at the crop's sampling
/// density. The renderer uses it to preserve physical pixel size, as export
/// tiles do; it is not an additional image allocation.
public struct PreviewZoomDetailPlan: Equatable, Sendable {
    public let transform: PreviewZoomTransform
    public let viewportSize: PreviewZoomSize
    public let imageSize: PreviewSize
    public let sourceSize: PreviewSize
    public let sourceCrop: PreviewZoomPixelRect
    public let targetSize: PreviewSize
    public let referenceSize: PreviewSize

    public init(
        transform: PreviewZoomTransform,
        viewportSize: PreviewZoomSize,
        imageSize: PreviewSize,
        sourceSize: PreviewSize,
        sourceCrop: PreviewZoomPixelRect,
        targetSize: PreviewSize,
        referenceSize: PreviewSize
    ) {
        self.transform = transform
        self.viewportSize = viewportSize
        self.imageSize = imageSize
        self.sourceSize = sourceSize
        self.sourceCrop = sourceCrop
        self.targetSize = targetSize
        self.referenceSize = referenceSize
    }
}

/// Pure geometry for aspect-fit preview zooming. All rectangles and offsets use
/// a top-left origin, matching SwiftUI's local coordinate space and RGBImage rows.
public enum PreviewZoomGeometry {
    public static let minimumScale = 1.0
    public static let maximumScale = 8.0
    public static let doubleTapScale = 2.0
    public static let detailThresholdScale = 2.0
    public static let detailMaximumLongEdge = 2048

    public static func clampedScale(_ scale: Double) -> Double {
        precondition(scale.isFinite, "Zoom scale must be finite")
        return min(maximumScale, max(minimumScale, scale))
    }

    /// The untransformed aspect-fit image rectangle, including letterboxing in
    /// the viewport but excluding any zoom or pan.
    public static func aspectFitRect(
        imageSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) -> PreviewZoomRect {
        validate(imageSize: imageSize, viewportSize: viewportSize)
        let imageWidth = Double(imageSize.width)
        let imageHeight = Double(imageSize.height)
        let fitScale = min(
            viewportSize.width / imageWidth,
            viewportSize.height / imageHeight
        )
        let width = imageWidth * fitScale
        let height = imageHeight * fitScale
        return PreviewZoomRect(
            x: (viewportSize.width - width) / 2,
            y: (viewportSize.height - height) / 2,
            width: width,
            height: height
        )
    }

    /// Clamps panning so a scaled image edge never crosses the corresponding
    /// viewport edge. An axis that still fits is centred and cannot pan.
    public static func clampedOffset(
        _ offset: PreviewZoomOffset,
        scale: Double,
        imageSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) -> PreviewZoomOffset {
        precondition(offset.x.isFinite && offset.y.isFinite, "Pan offset must be finite")
        let fitted = aspectFitRect(imageSize: imageSize, viewportSize: viewportSize)
        let validScale = clampedScale(scale)
        let limitX = max(0, (fitted.width * validScale - viewportSize.width) / 2)
        let limitY = max(0, (fitted.height * validScale - viewportSize.height) / 2)
        return PreviewZoomOffset(
            x: min(limitX, max(-limitX, offset.x)),
            y: min(limitY, max(-limitY, offset.y))
        )
    }

    public static func clamped(
        _ transform: PreviewZoomTransform,
        imageSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) -> PreviewZoomTransform {
        let scale = clampedScale(transform.scale)
        return PreviewZoomTransform(
            scale: scale,
            offset: clampedOffset(
                transform.offset,
                scale: scale,
                imageSize: imageSize,
                viewportSize: viewportSize
            )
        )
    }

    /// The displayed image rectangle after centred scaling and translation.
    public static func displayedRect(
        for transform: PreviewZoomTransform,
        imageSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) -> PreviewZoomRect {
        let fitted = aspectFitRect(imageSize: imageSize, viewportSize: viewportSize)
        precondition(transform.scale.isFinite, "Zoom scale must be finite")
        precondition(
            transform.offset.x.isFinite && transform.offset.y.isFinite,
            "Pan offset must be finite"
        )
        let width = fitted.width * transform.scale
        let height = fitted.height * transform.scale
        return PreviewZoomRect(
            x: fitted.midX + transform.offset.x - width / 2,
            y: fitted.midY + transform.offset.y - height / 2,
            width: width,
            height: height
        )
    }

    /// Applies a pinch while keeping the source point beneath `anchor` fixed.
    public static func magnified(
        from start: PreviewZoomTransform,
        by magnification: Double,
        anchor: PreviewZoomPoint,
        imageSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) -> PreviewZoomTransform {
        precondition(magnification.isFinite && magnification > 0, "Magnification must be finite and positive")
        precondition(anchor.x.isFinite && anchor.y.isFinite, "Pinch anchor must be finite")
        let start = clamped(start, imageSize: imageSize, viewportSize: viewportSize)
        let startRect = displayedRect(
            for: start, imageSize: imageSize, viewportSize: viewportSize
        )
        let scale = clampedScale(start.scale * magnification)
        let fitted = aspectFitRect(imageSize: imageSize, viewportSize: viewportSize)
        let newWidth = fitted.width * scale
        let newHeight = fitted.height * scale

        let u = (anchor.x - startRect.x) / startRect.width
        let v = (anchor.y - startRect.y) / startRect.height
        let newCenterX = anchor.x + (0.5 - u) * newWidth
        let newCenterY = anchor.y + (0.5 - v) * newHeight
        let proposed = PreviewZoomTransform(
            scale: scale,
            offset: PreviewZoomOffset(
                x: newCenterX - fitted.midX,
                y: newCenterY - fitted.midY
            )
        )
        return clamped(proposed, imageSize: imageSize, viewportSize: viewportSize)
    }

    /// Fit when already zoomed; otherwise zoom to 2× around the double tap.
    public static func doubleTapTransform(
        from current: PreviewZoomTransform,
        at location: PreviewZoomPoint,
        imageSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) -> PreviewZoomTransform {
        guard current.scale <= minimumScale else { return .fit }
        return magnified(
            from: current,
            by: doubleTapScale / current.scale,
            anchor: location,
            imageSize: imageSize,
            viewportSize: viewportSize
        )
    }

    /// Maps the visible part of the transformed, aspect-fit preview into
    /// continuous EXIF-upright source-pixel coordinates.
    public static func sourceCropRect(
        transform: PreviewZoomTransform,
        imageSize: PreviewSize,
        sourceSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) -> PreviewZoomRect? {
        validate(imageSize: sourceSize, viewportSize: viewportSize)
        let displayed = displayedRect(
            for: transform, imageSize: imageSize, viewportSize: viewportSize
        )
        let minX = max(0, displayed.minX)
        let minY = max(0, displayed.minY)
        let maxX = min(viewportSize.width, displayed.maxX)
        let maxY = min(viewportSize.height, displayed.maxY)
        guard maxX > minX, maxY > minY else { return nil }

        let visible = PreviewZoomRect(
            x: minX, y: minY, width: maxX - minX, height: maxY - minY
        )
        let source = sourceRect(
            forViewRect: visible,
            transform: transform,
            imageSize: imageSize,
            sourceSize: sourceSize,
            viewportSize: viewportSize
        )
        let sourceWidth = Double(sourceSize.width)
        let sourceHeight = Double(sourceSize.height)
        let x = min(sourceWidth, max(0, source.x))
        let y = min(sourceHeight, max(0, source.y))
        let maxSourceX = min(sourceWidth, max(0, source.maxX))
        let maxSourceY = min(sourceHeight, max(0, source.maxY))
        return PreviewZoomRect(
            x: x, y: y, width: maxSourceX - x, height: maxSourceY - y
        )
    }

    /// Maps any view rectangle, including one partially outside the viewport,
    /// into continuous source-pixel coordinates.
    public static func sourceRect(
        forViewRect viewRect: PreviewZoomRect,
        transform: PreviewZoomTransform,
        imageSize: PreviewSize,
        sourceSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) -> PreviewZoomRect {
        validate(imageSize: sourceSize, viewportSize: viewportSize)
        precondition(
            viewRect.x.isFinite && viewRect.y.isFinite &&
                viewRect.width.isFinite && viewRect.height.isFinite,
            "View rectangle must be finite"
        )
        let displayed = displayedRect(
            for: transform, imageSize: imageSize, viewportSize: viewportSize
        )
        let unitWidth = Double(sourceSize.width) / displayed.width
        let unitHeight = Double(sourceSize.height) / displayed.height
        return PreviewZoomRect(
            x: (viewRect.x - displayed.x) * unitWidth,
            y: (viewRect.y - displayed.y) * unitHeight,
            width: viewRect.width * unitWidth,
            height: viewRect.height * unitHeight
        )
    }

    /// Inverse of `sourceRect(forViewRect:...)`: places a source-pixel rectangle in the
    /// transformed viewport. This also positions the high-detail overlay.
    public static func viewRect(
        forSourceRect sourceRect: PreviewZoomRect,
        transform: PreviewZoomTransform,
        imageSize: PreviewSize,
        sourceSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) -> PreviewZoomRect {
        validate(imageSize: sourceSize, viewportSize: viewportSize)
        precondition(
            sourceRect.x.isFinite && sourceRect.y.isFinite &&
                sourceRect.width.isFinite && sourceRect.height.isFinite,
            "Source rectangle must be finite"
        )
        let displayed = displayedRect(
            for: transform, imageSize: imageSize, viewportSize: viewportSize
        )
        let unitWidth = displayed.width / Double(sourceSize.width)
        let unitHeight = displayed.height / Double(sourceSize.height)
        return PreviewZoomRect(
            x: displayed.x + sourceRect.x * unitWidth,
            y: displayed.y + sourceRect.y * unitHeight,
            width: sourceRect.width * unitWidth,
            height: sourceRect.height * unitHeight
        )
    }

    /// Produces an integer source crop and its output density. The target is
    /// sampled at the device's pixels-per-view-point density unless that would
    /// exceed the 2048-pixel long-edge cap. Rounding the source crop outwards
    /// retains every visible source pixel; `viewRect(forSourceRect:)` includes
    /// that tiny apron when positioning the overlay.
    public static func detailPlan(
        transform: PreviewZoomTransform,
        imageSize: PreviewSize,
        sourceSize: PreviewSize,
        viewportSize: PreviewZoomSize,
        displayScale: Double,
        maximumLongEdge: Int = PreviewZoomGeometry.detailMaximumLongEdge
    ) -> PreviewZoomDetailPlan? {
        precondition(displayScale.isFinite && displayScale > 0, "Display scale must be finite and positive")
        precondition(maximumLongEdge > 0, "Detail long-edge cap must be positive")
        let transform = clamped(
            transform, imageSize: imageSize, viewportSize: viewportSize
        )
        guard let visible = sourceCropRect(
            transform: transform,
            imageSize: imageSize,
            sourceSize: sourceSize,
            viewportSize: viewportSize
        ) else { return nil }

        let minX = max(0, Int(visible.minX.rounded(.down)))
        let minY = max(0, Int(visible.minY.rounded(.down)))
        let maxX = min(sourceSize.width, Int(visible.maxX.rounded(.up)))
        let maxY = min(sourceSize.height, Int(visible.maxY.rounded(.up)))
        guard maxX > minX, maxY > minY else { return nil }
        let crop = PreviewZoomPixelRect(
            x: minX, y: minY, width: maxX - minX, height: maxY - minY
        )
        let cropViewRect = viewRect(
            forSourceRect: crop.continuous,
            transform: transform,
            imageSize: imageSize,
            sourceSize: sourceSize,
            viewportSize: viewportSize
        )
        let viewLongEdge = max(cropViewRect.width, cropViewRect.height)
        guard viewLongEdge > 0 else { return nil }
        let samplingScale = min(
            displayScale,
            Double(maximumLongEdge) / viewLongEdge
        )
        let targetWidth = max(1, Int((cropViewRect.width * samplingScale).rounded()))
        let targetHeight = max(1, Int((cropViewRect.height * samplingScale).rounded()))

        let referenceWidth = max(
            targetWidth,
            Int((Double(sourceSize.width) * Double(targetWidth) / Double(crop.width)).rounded())
        )
        let referenceHeight = max(
            targetHeight,
            Int((Double(sourceSize.height) * Double(targetHeight) / Double(crop.height)).rounded())
        )
        return PreviewZoomDetailPlan(
            transform: transform,
            viewportSize: viewportSize,
            imageSize: imageSize,
            sourceSize: sourceSize,
            sourceCrop: crop,
            targetSize: PreviewSize(width: targetWidth, height: targetHeight),
            referenceSize: PreviewSize(width: referenceWidth, height: referenceHeight)
        )
    }

    private static func validate(
        imageSize: PreviewSize,
        viewportSize: PreviewZoomSize
    ) {
        precondition(imageSize.width > 0 && imageSize.height > 0, "Image dimensions must be positive")
        precondition(
            viewportSize.width.isFinite && viewportSize.height.isFinite &&
                viewportSize.width > 0 && viewportSize.height > 0,
            "Viewport dimensions must be finite and positive"
        )
    }
}
