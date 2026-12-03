import CoreGraphics
import FilmPhysics
import Foundation
import FrameCore
import LightSufferPreview
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct RenderedPreviewDetail: @unchecked Sendable {
    let image: CGImage
    let plan: PreviewZoomDetailPlan
}

@MainActor
final class PreviewViewModel: ObservableObject {
    enum Activity: Equatable {
        case idle
        case loading
        case rendering
    }

    /// The state of the full-resolution export.
    enum ExportState: Equatable {
        case idle
        case running(ExportProgress)
        case cancelled
        case saved(String)
        case failed(String)
    }

    @Published private(set) var activity: Activity = .idle
    @Published private(set) var originalImage: CGImage?
    @Published private(set) var gradedImage: CGImage?
    /// The 1280 pixel grade with the border of the export; `nil` when no
    /// border is selected.
    @Published private(set) var framedImage: CGImage?
    /// A transient visible-crop render for the current settled zoom. The base
    /// preview remains visible whenever this is nil or being rendered.
    @Published private(set) var detail: RenderedPreviewDetail?
    @Published private(set) var detailErrorMessage: String?
    @Published private(set) var backendName: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var look: StockCatalog.Look
    @Published var adjustments: PreviewAdjustments {
        didSet {
            guard adjustments != oldValue else { return }
            let previousGeneration = session.currentGeneration
            session.adjustments = adjustments
            guard session.currentGeneration != previousGeneration else { return }
            renderDidInvalidate()
            refreshAdvancedParameters()
        }
    }
    /// RAW / input-colour policy is part of the same debounced generation.
    /// A change re-decodes the original bytes before rendering new pixels.
    @Published var inputSettings: PhotoInputSettings {
        didSet {
            guard inputSettings != oldValue else { return }
            let previousGeneration = session.currentGeneration
            session.inputSettings = inputSettings
            guard session.currentGeneration != previousGeneration else { return }
            renderDidInvalidate()
            refreshAdvancedParameters()
        }
    }
    /// The advanced overrides of the parameter panel.  They are written on
    /// top of the digested look and before the basic adjustments, so the
    /// Adjustments sheet still wins for the controls it owns.  A change
    /// invalidates the same generation as a physical adjustment.
    @Published var advancedOverrides: AdvancedOverrides {
        didSet {
            guard advancedOverrides != oldValue else { return }
            let previousGeneration = session.currentGeneration
            session.advancedOverrides = advancedOverrides
            guard session.currentGeneration != previousGeneration else { return }
            renderDidInvalidate()
            refreshAdvancedParameters()
        }
    }
    /// The parameters the panel displays: the digested look, the advanced
    /// overrides, the basic adjustments and the input tags.
    @Published private(set) var advancedParameters: PipelineParams?
    @Published private(set) var photoKind: PhotoKind?
    @Published private(set) var inputStatus: String?

    var isRAWPhoto: Bool { photoKind?.isRAW == true }
    var sourceSize: PreviewSize? { preparedPhoto?.sourceSize }

    // MARK: - The export

    @Published private(set) var exportState: ExportState = .idle
    @Published private(set) var exportBorderStyle: BorderStyle = .none
    @Published private(set) var exportFormat: ExportFormat = .jpeg
    /// The look of the running export: an export keeps the snapshot it was
    /// started with, so a later change of the look does not modify it.
    @Published private(set) var exportSnapshotName: String?
    /// The last completed temporary file. A normal Photos export can be shared
    /// again without another render or another authorization request.
    @Published private(set) var shareURL: URL?
    /// Non-nil presents the activity controller for a share-only export.
    @Published private(set) var shareItem: ExportShareItem?

    private let session: PreviewSession
    private var selectionID = 0
    private var preparedPhoto: PreparedPhoto?
    private var loadTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var renderedRequest: PreviewRenderRequest?
    private var detailTask: Task<Void, Never>?
    private var detailGeneration: UInt64 = 0
    private var advancedRefreshTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var exportCancellation: ExportCancellation?
    private var exportGeneration: UInt64 = 0
    private var exportDestination: ExportDestination = .photoLibrary

    init() {
        let session = PreviewSession()
        self.session = session
        self.look = session.look
        self.adjustments = session.adjustments
        self.inputSettings = session.inputSettings
        self.advancedOverrides = session.advancedOverrides

        // MainQueuePreviewRenderScheduler calls back on the main queue.  The
        // task hop gives this MainActor view model an explicit isolation handoff.
        session.onRender = { [weak self] request in
            Task { @MainActor in
                self?.render(request)
            }
        }

        loadBundledTestImageIfRequested()
    }

    var films: [StockDescriptor] { session.availableFilms }
    var printMedia: [StockDescriptor] { session.availablePrintMedia }

    var outputSelection: String {
        look.print?.stock ?? PreviewLook.directScanIdentifier
    }

    /// Whether an export is running right now.
    var isExportRunning: Bool {
        if case .running = exportState { return true }
        return false
    }

    /// Whether the export button may be used.
    var canExport: Bool {
        preparedPhoto != nil && !isExportRunning
    }

    func selectFilm(stock: String) {
        performLookChange {
            try session.selectFilm(stock: stock)
        }
    }

    func selectOutput(_ selection: String) {
        performLookChange {
            if selection == PreviewLook.directScanIdentifier {
                try session.selectDirectScan()
            } else {
                try session.selectPrint(stock: selection)
            }
        }
    }

    func select(_ item: PhotosPickerItem?) {
        let currentSelection = beginPhotoSelection()
        guard let item else {
            activity = .idle
            return
        }
        activity = .loading
        let pickerTypeIdentifier = item.supportedContentTypes.first?.identifier
        let decodeSettings = inputSettings

        loadTask = Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw PreviewSelectionError.emptyPhoto
                }
                try await decodePhoto(
                    data: data,
                    typeIdentifier: pickerTypeIdentifier,
                    filename: nil,
                    settings: decodeSettings,
                    selection: currentSelection
                )
            } catch {
                photoLoadDidFail(error, selection: currentSelection)
            }
        }
    }

    /// XCUITest launches bypass Photos with a known, tiny sRGB source. The
    /// resource is inert during normal launches: no argument, no bundled read.
    private func loadBundledTestImageIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-UITestImage") else { return }
        do {
            guard let url = Bundle.main.url(
                forResource: "UITestImage", withExtension: "jpg"
            ) else {
                throw PreviewSelectionError.missingUITestImage
            }
            let data = try Data(contentsOf: url)
            let currentSelection = beginPhotoSelection()
            let decodeSettings = inputSettings
            activity = .loading
            loadTask = Task {
                do {
                    try await decodePhoto(
                        data: data,
                        typeIdentifier: UTType.jpeg.identifier,
                        filename: url.lastPathComponent,
                        settings: decodeSettings,
                        selection: currentSelection
                    )
                } catch {
                    photoLoadDidFail(error, selection: currentSelection)
                }
            }
        } catch {
            activity = .idle
            errorMessage = error.localizedDescription
        }
    }

    /// Invalidates all work belonging to the previous picker item or injected
    /// test image, and resets the per-photo input policy exactly once.
    private func beginPhotoSelection() -> Int {
        selectionID += 1
        loadTask?.cancel()
        renderTask?.cancel()
        loadTask = nil
        renderTask = nil
        renderedRequest = nil
        invalidateDetail()
        // The session's documented new-photo policy resets WB and colour-space
        // settings, preventing a processed photo from inheriting RAW-only WB.
        session.photoDidChange(resetInputSettings: true)
        inputSettings = session.inputSettings

        // A new photo invalidates a running export and the previous photo's
        // completed share action. Its temp bytes remain until the next export's
        // documented cleanup, but can no longer be shared accidentally here.
        cancelExport()
        shareURL = nil
        shareItem = nil
        exportState = .idle

        errorMessage = nil
        backendName = nil
        preparedPhoto = nil
        originalImage = nil
        gradedImage = nil
        framedImage = nil
        photoKind = nil
        inputStatus = nil
        return selectionID
    }

    /// Shared picker/test-image decode and publication path. Decoding and the
    /// subsequent physical render use the same session generation policy.
    private func decodePhoto(
        data: Data,
        typeIdentifier: String?,
        filename: String?,
        settings: PhotoInputSettings,
        selection currentSelection: Int
    ) async throws {
        try Task.checkCancellation()
        let prepared = try await Task.detached(priority: .userInitiated) {
            try PhotoDecoder.decode(
                data: data,
                typeIdentifier: typeIdentifier,
                filename: filename,
                settings: settings
            )
        }.value
        try Task.checkCancellation()
        guard currentSelection == selectionID else { return }

        preparedPhoto = prepared
        originalImage = prepared.original
        photoKind = prepared.kind
        inputStatus = prepared.inputStatus
        activity = .rendering
        // Look changes made while decoding are already reflected in the
        // session generation and in the request it will emit.
        session.photoBecameReady()
    }

    private func photoLoadDidFail(_ error: Error, selection currentSelection: Int) {
        guard currentSelection == selectionID,
              !Task.isCancelled,
              !(error is CancellationError) else { return }
        activity = .idle
        errorMessage = error.localizedDescription
    }

    private func performLookChange(_ change: () throws -> Void) {
        do {
            let previousGeneration = session.currentGeneration
            try change()
            look = session.look
            guard session.currentGeneration != previousGeneration else { return }
            errorMessage = nil
            renderDidInvalidate()
            refreshAdvancedParameters()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - The advanced parameters

    /// Sets one advanced override.
    ///
    /// The value is refused when the parameter is not applied by the panel
    /// (an unported parameter) or when the engine does not support it.
    func setAdvancedValue(_ value: AdvancedValue, for path: String) {
        var overrides = advancedOverrides
        guard overrides.set(value, for: path) else { return }
        advancedOverrides = overrides
    }

    /// Removes every advanced override.
    ///
    /// The next render is the digested look, the basic adjustments and the
    /// input settings: the digest of the stock is preserved.
    func resetAdvancedOverrides() {
        guard !advancedOverrides.isEmpty else { return }
        var overrides = advancedOverrides
        overrides.removeAll()
        advancedOverrides = overrides
    }

    /// Removes the advanced overrides of one section.
    func resetAdvancedSection(_ section: AdvancedSection) {
        let paths = AdvancedParams.paths(in: section)
        let remaining = advancedOverrides.removing(paths: paths)
        guard remaining != advancedOverrides else { return }
        advancedOverrides = remaining
    }

    /// Whether a section holds at least one override.
    func hasAdvancedOverride(in section: AdvancedSection) -> Bool {
        advancedOverrides.contains(section: section)
    }

    /// Recomputes the parameters the panel displays.
    ///
    /// The digest, the overrides, the basic adjustments and the input tags
    /// are rebuilt off the main actor; the result is published for the
    /// sheet.  A refresh that is still running when a new one starts is
    /// cancelled: the panel always shows the newest state.
    func refreshAdvancedParameters() {
        let look = self.look
        let adjustments = self.adjustments
        let inputSettings = self.inputSettings
        let overrides = self.advancedOverrides
        advancedRefreshTask?.cancel()
        advancedRefreshTask = Task {
            let params = try? await Task.detached(priority: .userInitiated) {
                try PreviewLook.pipelineParams(
                    for: look,
                    adjustments: adjustments,
                    inputSettings: inputSettings,
                    advancedOverrides: overrides
                )
            }.value
            guard !Task.isCancelled else { return }
            self.advancedParameters = params
        }
    }

    private func renderDidInvalidate() {
        renderTask?.cancel()
        renderTask = nil
        renderedRequest = nil
        invalidateDetail()
        errorMessage = nil
        if preparedPhoto != nil {
            // This covers both the debounce interval and the actual render.
            activity = .rendering
        }
    }

    private func render(_ request: PreviewRenderRequest) {
        guard session.isCurrent(request.generation),
              let currentPhoto = preparedPhoto else { return }

        activity = .rendering
        renderTask?.cancel()
        renderTask = Task {
            do {
                // Parameter/profile loading, backend creation and the complete
                // physical render all stay off the main actor.  Engine rendering
                // is synchronous, so cancellation is enforced by the generation
                // check when the detached work returns.
                let decodedAndRendered = try await Task.detached(priority: .userInitiated) {
                    // WB and input-space changes require new pixels, not merely
                    // new IO tags. Decode the retained original bytes after the
                    // same debounce used by physical adjustments.
                    let decoded = try currentPhoto.inputSettings == request.inputSettings
                        ? currentPhoto
                        : PhotoDecoder.decode(
                            data: currentPhoto.source.data,
                            typeIdentifier: currentPhoto.source.typeIdentifier,
                            filename: currentPhoto.source.filename,
                            settings: request.inputSettings
                        )
                    let rendered = try PreviewRenderer.render(decoded, request: request)
                    return (decoded, rendered)
                }.value
                try Task.checkCancellation()
                guard let accepted = session.accept(
                    decodedAndRendered,
                    for: request.generation
                ) else { return }

                self.preparedPhoto = accepted.0
                originalImage = accepted.0.original
                photoKind = accepted.0.kind
                inputStatus = accepted.0.inputStatus
                gradedImage = accepted.1.image
                renderedRequest = request
                backendName = accepted.1.backendName
                errorMessage = nil
                activity = .idle
                // The border of the export is shown on the preview too, with
                // the layout of the full resolution frame.
                applyBorderPreview()
            } catch {
                guard session.isCurrent(request.generation),
                      !Task.isCancelled,
                      !(error is CancellationError) else { return }
                activity = .idle
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - The export

    /// Selects the border of the export.
    ///
    /// The border is painted around the picture; the picture itself is never
    /// cropped.  The preview shows the same layout as the export.
    func selectBorder(style: BorderStyle) {
        guard style != exportBorderStyle else { return }
        exportBorderStyle = style
        invalidateDetail()
        applyBorderPreview()
    }

    /// Selects the format of the export.
    func selectFormat(format: ExportFormat) {
        exportFormat = format
    }

    /// Frames the 1280 pixel preview with the selected border.
    ///
    /// The layout is computed from the size of the **full** source frame, so
    /// the border of the preview has the proportions of the border of the
    /// export.  The film grade itself stays the existing 1280 pixel render.
    private func applyBorderPreview() {
        guard let gradedImage, let preparedPhoto else {
            framedImage = nil
            return
        }
        guard exportBorderStyle != .none else {
            framedImage = nil
            return
        }
        do {
            framedImage = try FramedImageRenderer.renderPreview(
                photo: gradedImage,
                sourceSize: preparedPhoto.sourceSize,
                style: exportBorderStyle,
                stockName: look.film.name
            )
        } catch {
            framedImage = nil
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Zoom detail

    /// Invalidates the debounce/render as soon as a zoom gesture changes. The
    /// 1280 px image remains on screen until a new crop has been accepted.
    func zoomDidChange() {
        invalidateDetail()
    }

    /// Debounces the end of a pinch, pan, double tap or viewport change by
    /// 300 ms. Crop work runs off the main actor and is accepted only if both
    /// the preview generation and zoom generation are still current.
    func zoomDidSettle(_ plan: PreviewZoomDetailPlan?) {
        invalidateDetail()
        guard let plan,
              plan.transform.scale >= PreviewZoomGeometry.detailThresholdScale,
              exportBorderStyle == .none,
              let photo = preparedPhoto,
              let gradedImage,
              plan.imageSize == PreviewSize(
                width: gradedImage.width, height: gradedImage.height
              ),
              plan.sourceSize == photo.sourceSize,
              let request = renderedRequest,
              session.isCurrent(request.generation) else { return }

        let generation = detailGeneration
        let selection = selectionID
        detailTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
                try Task.checkCancellation()
                guard let self,
                      generation == self.detailGeneration,
                      selection == self.selectionID else { return }

                let rendered = try await Task.detached(priority: .userInitiated) {
                    let crop = try PhotoDecoder.decodeCrop(
                        photo: photo,
                        crop: plan.sourceCrop,
                        targetSize: plan.targetSize,
                        settings: request.inputSettings
                    )
                    let output = try PreviewRenderer.renderDetail(
                        meteringPhoto: photo,
                        crop: crop,
                        request: request,
                        plan: plan
                    )
                    return RenderedPreviewDetail(image: output.image, plan: plan)
                }.value
                try Task.checkCancellation()
                guard generation == self.detailGeneration,
                      selection == self.selectionID,
                      self.session.isCurrent(request.generation) else { return }
                self.detail = rendered
                self.detailTask = nil
            } catch {
                guard let self,
                      generation == self.detailGeneration,
                      selection == self.selectionID,
                      !Task.isCancelled,
                      !(error is CancellationError) else { return }
                self.detailErrorMessage =
                    "Zoom detail is unavailable; showing the standard preview. \(error.localizedDescription)"
                self.detailTask = nil
            }
        }
    }

    private func invalidateDetail() {
        detailGeneration &+= 1
        detailTask?.cancel()
        detailTask = nil
        detail = nil
        detailErrorMessage = nil
    }

    /// Starts the full-resolution export.
    ///
    /// The export runs on the snapshot of the look, the adjustments, the input
    /// settings, the border and the format of this moment: a later look change does
    /// not modify the file that is being written.  A newer export cancels the
    /// running one.
    func startExport(destination: ExportDestination = .photoLibrary) {
        guard let photo = preparedPhoto else { return }
        guard !isExportRunning else { return }

        let request = ExportRequest(
            look: look,
            adjustments: adjustments,
            inputSettings: inputSettings,
            advancedOverrides: advancedOverrides,
            format: exportFormat,
            quality: ExportRequest.defaultQuality,
            borderStyle: exportBorderStyle,
            stockName: look.film.name,
            sourceOrientation: photo.source.orientation
        )

        // A newer export cancels the previous one.
        exportCancellation?.cancel()
        exportTask?.cancel()

        exportGeneration &+= 1
        let generation = exportGeneration
        let cancellation = ExportCancellation()
        exportCancellation = cancellation
        exportDestination = destination
        shareURL = nil
        shareItem = nil
        exportSnapshotName = look.name
        exportState = .running(ExportProgress(stage: .decoding, fractionCompleted: 0))

        let report: @Sendable (ExportProgress) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self, self.exportGeneration == generation else { return }
                guard self.isExportRunning else { return }
                self.exportState = .running(progress)
            }
        }

        exportTask = Task {
            do {
                // The whole export (the decode, the tiled render, the framing,
                // the encoding and the save) stays off the main actor.
                let outcome = try await Task.detached(priority: .userInitiated) {
                    try await ExportPipeline.run(
                        photo: photo,
                        request: request,
                        progress: report,
                        cancellation: cancellation,
                        destination: destination
                    )
                }.value
                try Task.checkCancellation()
                guard generation == exportGeneration else { return }
                exportCancellation = nil
                exportSnapshotName = nil
                shareURL = outcome.fileURL
                if destination == .share {
                    shareItem = ExportShareItem(url: outcome.fileURL)
                }
                exportState = .saved(summary(for: outcome))
            } catch {
                guard generation == exportGeneration else { return }
                exportCancellation = nil
                exportSnapshotName = nil
                if error is CancellationError || (error as? ExportPipelineError) == .cancelled {
                    exportState = .cancelled
                } else {
                    exportState = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Dismisses the activity controller without deleting the completed file;
    /// its ShareLink remains available until the next export or photo selection.
    func dismissShare() {
        shareItem = nil
    }

    /// Cancels the running export.
    ///
    /// The export stops at the next stage or at the next tile; a render that
    /// is already running may finish, and its result is then discarded.
    func cancelExport() {
        guard isExportRunning else { return }
        exportCancellation?.cancel()
        exportCancellation = nil
        exportTask?.cancel()
        exportTask = nil
        // The generation invalidates the result of the cancelled export.
        exportGeneration &+= 1
        exportSnapshotName = nil
        exportState = .cancelled
    }

    /// The text of the progress of an export.
    func exportProgressText(_ progress: ExportProgress) -> String {
        switch progress.stage {
        case .decoding:
            return "Decoding the full-resolution photo…"
        case .planning:
            return "Planning the tiles…"
        case .rendering:
            guard progress.totalTiles > 1 else {
                return "Rendering the full-resolution grade…"
            }
            return "Rendering tile \(min(progress.completedTiles + 1, progress.totalTiles)) of \(progress.totalTiles)…"
        case .framing:
            return "Drawing the border…"
        case .encoding:
            return "Encoding…"
        case .saving:
            switch exportDestination {
            case .photoLibrary:
                return "Saving to the photo library…"
            case .share:
                return "Preparing the file to share…"
            }
        }
    }

    private func summary(for outcome: ExportOutcome) -> String {
        let megabytes = Double(outcome.byteCount) / 1_048_576
        let details = String(
            format: "%.1f MB, %d tile(s), %@ backend.",
            megabytes,
            outcome.tileCount,
            outcome.backendName
        )
        switch outcome.destination {
        case .photoLibrary:
            return "Saved to your photo library. \(details)"
        case .share:
            return "Ready to share. \(details)"
        }
    }
}

private enum PreviewSelectionError: LocalizedError {
    case emptyPhoto
    case missingUITestImage

    var errorDescription: String? {
        switch self {
        case .emptyPhoto:
            return "The selected photo did not provide any image data."
        case .missingUITestImage:
            return "The UI test image is missing from the app bundle."
        }
    }
}
