import FilmPhysics
import LightSufferPreview
import XCTest

final class SRGB16PixelBufferTests: XCTestCase {
    func testPackingClampsFiniteValuesAndRoundsToNearestUInt16() throws {
        let packed = try SRGB16PixelBuffer.pack(
            encodedSRGB: [0, 0.5, 1, -0.25, 1.25, 0.25]
        )
        XCTAssertEqual(packed, [0, 32_768, 65_535, 0, 65_535, 16_384])
    }

    func testRGBChannelOrderAndOpaqueRGBAExpansion() throws {
        let pixels = try SRGB16PixelBuffer(
            encodedSRGB: RGBImage(
                width: 2,
                height: 1,
                data: [0, 0.5, 1, 1, 0.25, 0]
            )
        )
        XCTAssertEqual(pixels.rgb, [0, 32_768, 65_535, 65_535, 16_384, 0])
        XCTAssertEqual(
            pixels.rgbaComponents(),
            [
                0, 32_768, 65_535, 65_535,
                65_535, 16_384, 0, 65_535,
            ]
        )
    }

    func testEveryNonFiniteComponentIsAnErrorNeverAReplacement() {
        for (index, value) in [Double.nan, .infinity, -.infinity].enumerated() {
            var values: [Double] = [0, 0.5, 1]
            values[index] = value
            XCTAssertThrowsError(try SRGB16PixelBuffer.pack(encodedSRGB: values)) { error in
                XCTAssertEqual(
                    error as? SRGB16PixelBufferError,
                    .nonFiniteComponent(index: index)
                )
            }
        }

        XCTAssertThrowsError(
            try SRGB16PixelBuffer(
                encodedSRGB: RGBImage(width: 1, height: 1, data: [0, .nan, 1])
            )
        ) { error in
            XCTAssertEqual(
                error as? SRGB16PixelBufferError,
                .nonFiniteComponent(index: 1)
            )
        }
    }

    func testMalformedBuffersAreRejected() {
        XCTAssertThrowsError(
            try SRGB16PixelBuffer(width: 0, height: 1, rgb: [])
        ) { error in
            XCTAssertEqual(error as? SRGB16PixelBufferError, .invalidDimensions)
        }
        XCTAssertThrowsError(
            try SRGB16PixelBuffer(width: 1, height: 1, rgb: [0, 0])
        ) { error in
            XCTAssertEqual(error as? SRGB16PixelBufferError, .invalidComponentCount)
        }
        XCTAssertThrowsError(
            try SRGB16PixelBuffer(
                encodedSRGB: RGBImage(width: 1, height: 1, data: [0, 0])
            )
        ) { error in
            XCTAssertEqual(error as? SRGB16PixelBufferError, .invalidComponentCount)
        }
    }

    func testSixteenBitComponentsUseTheSameCropAndStitchLayout() throws {
        let rgb: [UInt16] = [1, 2, 3, 4, 5, 6]
        let cropped = try ExportImageBuffer.crop(
            rgb: rgb,
            width: 2,
            height: 1,
            to: ExportPixelRect(x: 1, y: 0, width: 1, height: 1)
        )
        XCTAssertEqual(cropped, [4, 5, 6])

        var destination = [UInt16](repeating: 0, count: 6)
        try ExportImageBuffer.stitch(
            rgb: cropped,
            into: &destination,
            width: 2,
            height: 1,
            at: ExportPixelRect(x: 1, y: 0, width: 1, height: 1)
        )
        XCTAssertEqual(destination, [0, 0, 0, 4, 5, 6])
    }
}
