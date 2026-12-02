import CoreGraphics
import FilmPhysics
import FilmPhysicsMetal
import Foundation
import LightSufferPreview
import Metal

struct RenderedPreview: @unchecked Sendable {
    let image: CGImage
    let backendName: String
}

enum PreviewRenderer {

    /// Runs synchronously; the view model calls this from a detached task.
    static func render(
        _ photo: PreparedPhoto,
        request: PreviewRenderRequest
    ) throws -> RenderedPreview {
        let params = try request.pipelineParams()
        let exposure = try AutoExposure.resolve(params: params, meteringImage: photo.input)
        return try render(exposure.apply(to: photo.input), params: exposure.params)
    }

    /// Renders the visible source crop for the settled zoom. Metering remains
    /// the canonical whole 1280 px preview, never the crop. Scaling the film
    /// format against the virtual whole-frame reference preserves physical
    /// pixel size at the detail render's higher sampling density.
    static func renderDetail(
        meteringPhoto: PreparedPhoto,
        crop: PreparedPhoto,
        request: PreviewRenderRequest,
        plan: PreviewZoomDetailPlan
    ) throws -> RenderedPreview {
        guard crop.input.width == plan.targetSize.width,
              crop.input.height == plan.targetSize.height else {
            throw PreviewRendererError.detailDimensionMismatch
        }
        let requested = try request.pipelineParams()
        let exposure = try AutoExposure.resolve(
            params: requested, meteringImage: meteringPhoto.input
        )
        let params = try ExportSpatialPolicy.parametersForTile(
            params: exposure.params,
            tileWidth: crop.input.width,
            tileHeight: crop.input.height,
            fullWidth: plan.referenceSize.width,
            fullHeight: plan.referenceSize.height
        )
        return try render(exposure.apply(to: crop.input), params: params)
    }

    private static func render(
        _ input: RGBImage,
        params: PipelineParams
    ) throws -> RenderedPreview {
        // Mallett–Yuksel 2019 is implemented by FilmPipeline, not by the
        // image-independent plan or Metal kernels. Select the CPU explicitly:
        // trying Metal here would either throw from FilmRenderPlan.build or,
        // worse, risk evaluating a hanatos2025 plan for the wrong method.
        // A Metal device alone is not enough: MetalBackend can return nil for
        // a missing command queue and can report a shader compilation error
        // through initializationError. Both cases also select the CPU.
        let backend: any FilmRenderBackend
        let backendName: String
        if FilmRenderPlan.supportsRGBToRawMethod(params.settings.rgbToRawMethod),
           let device = MTLCreateSystemDefaultDevice(),
           let metal = MetalBackend(device: device),
           metal.initializationError == nil {
            backend = metal
            backendName = "Metal"
        } else {
            backend = CPUBackend()
            backendName = "CPU"
        }

        let output = try backend.render(input, params: params)
        let pixels = try SRGBPixelBuffer(encodedSRGB: output)
        return RenderedPreview(
            image: try CGImagePixels.makeImage(from: pixels),
            backendName: backendName
        )
    }
}

private enum PreviewRendererError: LocalizedError {
    case detailDimensionMismatch

    var errorDescription: String? {
        "The decoded zoom-detail crop did not match its requested dimensions."
    }
}
