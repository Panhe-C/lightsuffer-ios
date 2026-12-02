//
//  ExportPipeline.swift
//  The single entry point of an export.
//
//  decode → plan → tiled render → frame → encode → save / share
//

import Foundation
import LightSufferPreview

/// Whether an export is saved to Photos or prepared only for system sharing.
/// The latter never requests Photos authorization.
enum ExportDestination: Equatable, Sendable {
    case photoLibrary
    case share
}

/// What an export produced.
struct ExportOutcome: Sendable {
    /// The number of tiles the frame was rendered with.
    let tileCount: Int
    /// The backend that rendered the tiles.
    let backendName: String
    /// The size of the encoded file, in bytes.
    let byteCount: Int
    /// The correctly named temporary file supplied to the share sheet.
    let fileURL: URL
    let destination: ExportDestination
}

enum ExportPipeline {

    /// Runs the whole export off the main actor.
    ///
    /// - Parameters:
    ///   - photo: the photo of the preview; the export decodes its source
    ///     again, at full resolution.
    ///   - request: the immutable snapshot of the look, the adjustments, the
    ///     border, the format and the orientation of the export.
    ///   - progress: the progress of the export.
    ///   - cancellation: the cooperative cancellation of the export.  It is
    ///     honoured between the stages and between the tiles; a render that is
    ///     already running may finish, and its result is then discarded.
    ///   - destination: add to Photos, or prepare only the temporary file for
    ///     sharing without requesting Photos authorization.
    static func run(
        photo: PreparedPhoto,
        request: ExportRequest,
        progress: @escaping @Sendable (ExportProgress) -> Void,
        cancellation: ExportCancellation,
        destination: ExportDestination = .photoLibrary
    ) async throws -> ExportOutcome {
        // A new export invalidates every previous temporary share URL. Clean
        // up even if this render is later cancelled or fails during decoding.
        try cancellation.check()
        try ExportShareFile.cleanup()

        let result = try ExportOrchestrator.render(
            photo: photo,
            request: request,
            budget: ExportOrchestrator.deviceBudget(),
            progress: progress,
            cancellation: cancellation
        )

        // The last moment a cancellation can stop the export before writing.
        try cancellation.check()
        progress(ExportProgress(stage: .saving, fractionCompleted: 0.97))
        let fileURL = try ExportShareFile.write(
            data: result.data,
            format: request.format,
            filmName: request.stockName
        )
        try cancellation.check()

        switch destination {
        case .photoLibrary:
            // TIFF is submitted as public.tiff just like JPEG/HEIC are sent as
            // their actual types. A Photos refusal is surfaced; nothing is
            // silently re-encoded into a different format.
            try await PhotoLibraryWriter.save(data: result.data, format: request.format)
        case .share:
            // No PHPhotoLibrary call on this path: sharing needs no Photos
            // permission and only exposes the temporary file URL.
            break
        }
        progress(ExportProgress(stage: .saving, fractionCompleted: 1))

        return ExportOutcome(
            tileCount: result.tileCount,
            backendName: result.backendName,
            byteCount: result.data.count,
            fileURL: fileURL,
            destination: destination
        )
    }
}
