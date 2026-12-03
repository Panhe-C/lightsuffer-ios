//
//  ExportShareFile.swift
//  Temporary-file naming and cleanup for the system share sheet.
//

import Foundation

/// Creates the file URL supplied to ShareLink / UIActivityViewController.
///
/// The files live in an app-owned directory below the system temporary
/// directory. Only that directory is cleaned, never the temp directory itself.
/// Sharing this URL does not read from or write to Photos.
public enum ExportShareFile {
    public static let directoryName = "LightSufferExports"

    /// The app-owned temporary export directory.
    public static func defaultDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.temporaryDirectory.appendingPathComponent(
            directoryName,
            isDirectory: true
        )
    }

    /// A deterministic, path-safe name such as
    /// `LightSuffer-Kodak-Portra-400-20261202-143005.tiff`.
    public static func filename(
        filmName: String,
        format: ExportFormat,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let film = sanitisedFilmName(filmName)
        return "LightSuffer-\(film)-\(formatter.string(from: date)).\(format.fileExtension)"
    }

    /// Removes all previous app-owned temporary exports. It is called when a
    /// new export starts and again before its completed file is written.
    public static func cleanup(
        directory: URL? = nil,
        fileManager: FileManager = .default
    ) throws {
        let directory = directory ?? defaultDirectory(fileManager: fileManager)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        let oldFiles = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        for file in oldFiles {
            try fileManager.removeItem(at: file)
        }
    }

    /// Replaces old temporary exports and writes the encoded bytes without any
    /// format conversion. The returned URL has the export's correct extension.
    public static func write(
        data: Data,
        format: ExportFormat,
        filmName: String,
        date: Date = Date(),
        timeZone: TimeZone = .current,
        directory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        let directory = directory ?? defaultDirectory(fileManager: fileManager)
        try cleanup(directory: directory, fileManager: fileManager)
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let url = directory.appendingPathComponent(
            filename(filmName: filmName, format: format, date: date, timeZone: timeZone),
            isDirectory: false
        )
        try data.write(to: url, options: .atomic)
        return url
    }

    private static func sanitisedFilmName(_ filmName: String) -> String {
        var result = ""
        var separatorPending = false
        for scalar in filmName.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if separatorPending && !result.isEmpty {
                    result.append("-")
                }
                result.append(contentsOf: String(scalar))
                separatorPending = false
            } else {
                // Spaces, slashes, dots and punctuation never reach the path
                // unchanged; a run of separators becomes one hyphen.
                separatorPending = true
            }
        }
        return result.isEmpty ? "Film" : result
    }
}
