//
//  ExportImageBuffer.swift
//  The crop and the stitch of the tiled full-resolution export.
//
//  `FilmPhysics.RGBImage` stores its pixels row major and **interleaved**
//  (`RGBRGB…`), three values per pixel, with no padding between the rows.
//  The helpers below copy whole rows, so a tile never disturbs the layout of
//  the buffer it comes from.
//

import FilmPhysics
import Foundation

public enum ExportImageBufferError: LocalizedError, Equatable {
    case invalidDimensions
    case rectangleOutOfBounds
    case sizeMismatch

    public var errorDescription: String? {
        switch self {
        case .invalidDimensions:
            return "The export image dimensions must be positive."
        case .rectangleOutOfBounds:
            return "The export tile rectangle lies outside the image."
        case .sizeMismatch:
            return "The export tile does not match the rectangle it is copied into."
        }
    }
}

/// The pixel helpers of the tiled export.
///
/// The export never rescales the grade: the interiors of the tiles partition
/// the original frame exactly, so the stitched image is bit-for-bit the same
/// picture as a single-pass render, up to the grain of the stochastic passes.
///
/// The engine-side `Double` buffer of `FilmPhysics.RGBImage` (the linear
/// ProPhoto input and encoded sRGB output of a tile) is supported alongside
/// tightly packed UInt8 / UInt16 output components. The exporter stitches only
/// those packed components, avoiding a full-frame `Double` output buffer.
public enum ExportImageBuffer {

    /// A zeroed buffer of the given size.
    public static func make(width: Int, height: Int) throws -> RGBImage {
        guard width > 0, height > 0 else { throw ExportImageBufferError.invalidDimensions }
        let count = width * height * 3
        return RGBImage(width: width, height: height, data: [Double](repeating: 0, count: count))
    }

    /// Copies a rectangle out of an image.
    ///
    /// The result has its own tightly packed rows; the source is untouched.
    public static func crop(_ image: RGBImage, to rect: ExportPixelRect) throws -> RGBImage {
        guard image.width > 0, image.height > 0 else {
            throw ExportImageBufferError.invalidDimensions
        }
        try validate(rect, in: image)
        var data = [Double](repeating: 0, count: rect.width * rect.height * 3)
        let rowValues = rect.width * 3
        for row in 0..<rect.height {
            let source = ((rect.y + row) * image.width + rect.x) * 3
            let destination = row * rowValues
            data.replaceSubrange(
                destination..<(destination + rowValues),
                with: image.data[source..<(source + rowValues)]
            )
        }
        return RGBImage(width: rect.width, height: rect.height, data: data)
    }

    /// Copies a tile into a destination image at a rectangle.
    ///
    /// The tile must have exactly the size of the rectangle; the parts of the
    /// destination outside the rectangle keep their value.
    public static func stitch(
        _ tile: RGBImage,
        into destination: inout RGBImage,
        at rect: ExportPixelRect
    ) throws {
        guard destination.width > 0, destination.height > 0 else {
            throw ExportImageBufferError.invalidDimensions
        }
        guard tile.width == rect.width, tile.height == rect.height else {
            throw ExportImageBufferError.sizeMismatch
        }
        try validate(rect, in: destination)
        let rowValues = rect.width * 3
        for row in 0..<rect.height {
            let source = row * rowValues
            let destinationStart = ((rect.y + row) * destination.width + rect.x) * 3
            destination.data.replaceSubrange(
                destinationStart..<(destinationStart + rowValues),
                with: tile.data[source..<(source + rowValues)]
            )
        }
    }

    // MARK: - The packed output components

    /// Copies a rectangle out of an interleaved RGB component buffer.
    ///
    /// JPEG/HEIC use UInt8 display components and TIFF uses UInt16. The same
    /// generic row copy keeps both paths in exactly the same RGBRGB… layout,
    /// while avoiding a full-frame `Double` buffer.
    public static func crop<Component>(
        rgb: [Component],
        width: Int,
        height: Int,
        to rect: ExportPixelRect
    ) throws -> [Component] {
        guard width > 0, height > 0 else { throw ExportImageBufferError.invalidDimensions }
        guard rgb.count == width * height * 3 else {
            throw ExportImageBufferError.sizeMismatch
        }
        try validate(rect, width: width, height: height)
        var result: [Component] = []
        result.reserveCapacity(rect.width * rect.height * 3)
        let rowComponents = rect.width * 3
        for row in 0..<rect.height {
            let source = ((rect.y + row) * width + rect.x) * 3
            result.append(contentsOf: rgb[source..<(source + rowComponents)])
        }
        return result
    }

    /// Copies an interleaved RGB tile into a destination component buffer.
    public static func stitch<Component>(
        rgb tile: [Component],
        into destination: inout [Component],
        width: Int,
        height: Int,
        at rect: ExportPixelRect
    ) throws {
        guard width > 0, height > 0 else { throw ExportImageBufferError.invalidDimensions }
        guard destination.count == width * height * 3 else {
            throw ExportImageBufferError.sizeMismatch
        }
        guard tile.count == rect.width * rect.height * 3 else {
            throw ExportImageBufferError.sizeMismatch
        }
        try validate(rect, width: width, height: height)
        let rowBytes = rect.width * 3
        for row in 0..<rect.height {
            let source = row * rowBytes
            let destinationStart = ((rect.y + row) * width + rect.x) * 3
            destination.replaceSubrange(
                destinationStart..<(destinationStart + rowBytes),
                with: tile[source..<(source + rowBytes)]
            )
        }
    }

    private static func validate(_ rect: ExportPixelRect, in image: RGBImage) throws {
        try validate(rect, width: image.width, height: image.height)
    }

    private static func validate(_ rect: ExportPixelRect, width: Int, height: Int) throws {
        guard rect.width > 0, rect.height > 0,
              rect.x >= 0, rect.y >= 0,
              rect.maxX <= width, rect.maxY <= height else {
            throw ExportImageBufferError.rectangleOutOfBounds
        }
    }
}
