import Foundation
import LightSufferPreview
import XCTest

final class ExportShareFileTests: XCTestCase {
    func testFilenameContainsSafeFilmTimestampAndCorrectExtension() throws {
        let timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(
            ExportShareFile.filename(
                filmName: "Kodak / Portra: 400",
                format: .tiff,
                date: date,
                timeZone: timeZone
            ),
            "LightSuffer-Kodak-Portra-400-19700101-000000.tiff"
        )
        XCTAssertEqual(
            ExportShareFile.filename(
                filmName: "Kodak Portra 400",
                format: .jpeg,
                date: date,
                timeZone: timeZone
            ),
            "LightSuffer-Kodak-Portra-400-19700101-000000.jpg"
        )
        XCTAssertEqual(
            ExportShareFile.filename(
                filmName: "Portra",
                format: .heic,
                date: date,
                timeZone: timeZone
            ),
            "LightSuffer-Portra-19700101-000000.heic"
        )
    }

    func testFilenameCannotEscapeTemporaryDirectory() throws {
        let timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let name = ExportShareFile.filename(
            filmName: "../../",
            format: .tiff,
            date: Date(timeIntervalSince1970: 0),
            timeZone: timeZone
        )
        XCTAssertEqual(name, "LightSuffer-Film-19700101-000000.tiff")
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.contains(".."))
    }

    func testDefaultStoreIsAnAppOwnedChildOfTheTemporaryDirectory() {
        let manager = FileManager.default
        let directory = ExportShareFile.defaultDirectory(fileManager: manager)
        XCTAssertEqual(directory.lastPathComponent, ExportShareFile.directoryName)
        XCTAssertEqual(
            directory.deletingLastPathComponent().standardizedFileURL,
            manager.temporaryDirectory.standardizedFileURL
        )
    }

    func testWriteReplacesOldExportsAndPreservesEncodedBytes() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(
            "LightSufferShareFileTests-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? manager.removeItem(at: directory) }
        let timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = Date(timeIntervalSince1970: 0)

        let first = try ExportShareFile.write(
            data: Data([1, 2, 3]),
            format: .jpeg,
            filmName: "Portra",
            date: date,
            timeZone: timeZone,
            directory: directory,
            fileManager: manager
        )
        XCTAssertTrue(manager.fileExists(atPath: first.path))
        XCTAssertEqual(try Data(contentsOf: first), Data([1, 2, 3]))

        let second = try ExportShareFile.write(
            data: Data([4, 5, 6, 7]),
            format: .tiff,
            filmName: "Portra",
            date: date,
            timeZone: timeZone,
            directory: directory,
            fileManager: manager
        )
        XCTAssertFalse(manager.fileExists(atPath: first.path))
        XCTAssertEqual(second.pathExtension, "tiff")
        XCTAssertEqual(second.deletingLastPathComponent(), directory)
        XCTAssertEqual(try Data(contentsOf: second), Data([4, 5, 6, 7]))

        try ExportShareFile.cleanup(directory: directory, fileManager: manager)
        XCTAssertFalse(manager.fileExists(atPath: second.path))
        XCTAssertTrue(manager.fileExists(atPath: directory.path))
    }
}
