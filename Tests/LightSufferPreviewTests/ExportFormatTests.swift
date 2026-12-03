import Foundation
import LightSufferPreview
import XCTest

final class ExportFormatTests: XCTestCase {
    func testTIFFRoundTripsAndLegacyCodableValuesStillDecode() throws {
        let tiffData = try JSONEncoder().encode(ExportFormat.tiff)
        XCTAssertEqual(String(data: tiffData, encoding: .utf8), "\"tiff\"")
        XCTAssertEqual(try JSONDecoder().decode(ExportFormat.self, from: tiffData), .tiff)

        // These are the complete pre-TIFF persisted values. Their raw strings
        // and decoding behaviour must remain stable when cases are added.
        for (json, expected) in [("\"jpeg\"", ExportFormat.jpeg), ("\"heic\"", .heic)] {
            let decoded = try JSONDecoder().decode(
                ExportFormat.self,
                from: Data(json.utf8)
            )
            XCTAssertEqual(decoded, expected)
            XCTAssertEqual(decoded.rawValue, expected.rawValue)
        }
    }

    func testFileExtensionsUTTypeIdentifiersAndMIMETypes() {
        XCTAssertEqual(ExportFormat.jpeg.fileExtension, "jpg")
        XCTAssertEqual(ExportFormat.heic.fileExtension, "heic")
        XCTAssertEqual(ExportFormat.tiff.fileExtension, "tiff")

        XCTAssertEqual(ExportFormat.jpeg.uniformTypeIdentifier, "public.jpeg")
        XCTAssertEqual(ExportFormat.heic.uniformTypeIdentifier, "public.heic")
        XCTAssertEqual(ExportFormat.tiff.uniformTypeIdentifier, "public.tiff")

        XCTAssertEqual(ExportFormat.jpeg.mimeType, "image/jpeg")
        XCTAssertEqual(ExportFormat.heic.mimeType, "image/heic")
        XCTAssertEqual(ExportFormat.tiff.mimeType, "image/tiff")
        XCTAssertEqual(ExportFormat.tiff.displayName, "TIFF")
    }

    func testLosslessTIFFIgnoresCompressionQuality() {
        let tiff = ExportRequest(
            look: PreviewLook.defaultLook,
            adjustments: PreviewAdjustments(),
            format: .tiff,
            quality: 0.37
        )
        XCTAssertTrue(ExportFormat.tiff.isLossless)
        XCTAssertFalse(ExportFormat.tiff.usesLossyCompressionQuality)
        XCTAssertNil(tiff.encodingQuality)
        // Retaining the immutable request value is harmless; the encoder policy
        // above is what prevents a lossy Image I/O destination property.
        XCTAssertEqual(tiff.quality, 0.37, accuracy: 1e-12)

        let jpeg = ExportRequest(
            look: PreviewLook.defaultLook,
            adjustments: PreviewAdjustments(),
            format: .jpeg,
            quality: 0.37
        )
        let heic = ExportRequest(
            look: PreviewLook.defaultLook,
            adjustments: PreviewAdjustments(),
            format: .heic,
            quality: 0.37
        )
        XCTAssertEqual(jpeg.encodingQuality ?? 0, 0.37, accuracy: 1e-12)
        XCTAssertEqual(heic.encodingQuality ?? 0, 0.37, accuracy: 1e-12)
    }

    func testOutputBitDepthSelection() {
        XCTAssertEqual(ExportFormat.jpeg.bitDepth, .eight)
        XCTAssertEqual(ExportFormat.heic.bitDepth, .eight)
        XCTAssertEqual(ExportFormat.tiff.bitDepth, .sixteen)
        XCTAssertEqual(ExportFormat.tiff.bitDepth.rawValue, 16)
        XCTAssertEqual(ExportFormat.jpeg.bitDepth.rawValue, 8)
    }
}
