//
//  SRGB16PixelBuffer.swift
//  Lossless TIFF output precision, shared by iOS and Linux tests.
//

import FilmPhysics
import Foundation

public enum SRGB16PixelBufferError: LocalizedError, Equatable {
    case invalidDimensions
    case invalidComponentCount
    case nonFiniteComponent(index: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidDimensions:
            return "The 16-bit export image dimensions must be positive."
        case .invalidComponentCount:
            return "The 16-bit export image does not contain tightly packed RGB pixels."
        case let .nonFiniteComponent(index):
            return "The 16-bit export image contains a non-finite component at index \(index)."
        }
    }
}

/// A 16-bit, row-major, interleaved RGB buffer in encoded sRGB.
///
/// The film engine has already applied the sRGB transfer function before this
/// buffer is built. Packing therefore performs no second colour transform.
/// Finite out-of-range components are clamped at the display/export boundary;
/// NaN and infinities are errors rather than values to hide or replace.
public struct SRGB16PixelBuffer: Equatable, Sendable {
    public static let maximumComponent = UInt16.max

    public let width: Int
    public let height: Int

    /// RGBRGB…, three 16-bit components per pixel, with no row padding.
    public let rgb: [UInt16]

    public init(width: Int, height: Int, rgb: [UInt16]) throws {
        let counts = try Self.expectedCounts(width: width, height: height)
        guard rgb.count == counts.rgb else {
            throw SRGB16PixelBufferError.invalidComponentCount
        }
        self.width = width
        self.height = height
        self.rgb = rgb
    }

    public init(encodedSRGB image: RGBImage) throws {
        let counts = try Self.expectedCounts(width: image.width, height: image.height)
        guard image.data.count == counts.rgb else {
            throw SRGB16PixelBufferError.invalidComponentCount
        }
        self.width = image.width
        self.height = image.height
        self.rgb = try Self.pack(encodedSRGB: image.data)
    }

    /// Packs unit-interval doubles to full-range UInt16 values, preserving the
    /// input channel order and rounding to the nearest integer. Every component
    /// is checked: a non-finite input throws and identifies its exact index.
    public static func pack(encodedSRGB values: [Double]) throws -> [UInt16] {
        var output: [UInt16] = []
        output.reserveCapacity(values.count)
        for (index, value) in values.enumerated() {
            guard value.isFinite else {
                throw SRGB16PixelBufferError.nonFiniteComponent(index: index)
            }
            let clamped = min(1.0, max(0.0, value))
            output.append(UInt16((clamped * Double(maximumComponent)).rounded()))
        }
        return output
    }

    /// Expands tightly packed RGB to opaque RGBA for Core Graphics. Components
    /// stay UInt16; the Apple adapter is responsible only for byte order.
    public func rgbaComponents() -> [UInt16] {
        var output: [UInt16] = []
        output.reserveCapacity(width * height * 4)
        for offset in stride(from: 0, to: rgb.count, by: 3) {
            output.append(rgb[offset])
            output.append(rgb[offset + 1])
            output.append(rgb[offset + 2])
            output.append(Self.maximumComponent)
        }
        return output
    }

    private static func expectedCounts(width: Int, height: Int) throws -> (rgb: Int, rgba: Int) {
        guard width > 0, height > 0 else {
            throw SRGB16PixelBufferError.invalidDimensions
        }
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (rgb, rgbOverflow) = pixels.multipliedReportingOverflow(by: 3)
        let (rgba, rgbaOverflow) = pixels.multipliedReportingOverflow(by: 4)
        guard !pixelOverflow, !rgbOverflow, !rgbaOverflow else {
            throw SRGB16PixelBufferError.invalidComponentCount
        }
        return (rgb, rgba)
    }
}
