# P4 app shell — interactive film preview

The SwiftUI app is an **Xcode-only application target**, not a Linux SwiftPM
application target.  The package continues to build on Linux and now also
contains `LightSufferPreview`, a Foundation-only helper library for geometry,
catalogue/session state, physical adjustments, RAW/input policy and pixel conversion. The app target itself imports
SwiftUI, PhotosUI, Image I/O, Core Graphics, Core Image and Metal only on iOS.

## Build

XcodeGen generates the project; the generated `.xcodeproj` is intentionally
not checked in.  CI generates it **after** its existing package-scheme loop,
so `xcodebuild -list` at the package root retains its previous meaning.

```bash
brew install xcodegen
xcodegen generate --spec project.yml
xcodebuild -project LightSuffer.xcodeproj \
  -scheme LightSuffer \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

Open `LightSuffer.xcodeproj` after generation to run the app.  The deployment
target is iOS 17.  The platform-neutral helper tests run through SwiftPM:

```bash
swift test --build-system native --filter LightSufferPreviewTests
```

## UI smoke tests (macOS / iOS Simulator)

`project.yml` also generates the `LightSufferUITests` XCUITest target and adds
it to the `LightSuffer` scheme's Test action.  Generate the project, choose an
available iPhone UDID, and run the same unsigned simulator test action as CI:

```bash
xcodegen generate --spec project.yml
xcrun simctl list devices available
UDID="paste-an-available-iPhone-UDID"
xcodebuild test \
  -project LightSuffer.xcodeproj \
  -scheme LightSuffer \
  -destination "id=${UDID}" \
  CODE_SIGNING_ALLOWED=NO \
  -resultBundlePath ui-tests.xcresult
```

Alternatively, open the generated project in Xcode, select an iPhone Simulator
and use **Product → Test**.  An existing `ui-tests.xcresult` must be removed
before repeating the command-line action.  CI queries
`xcrun simctl list devices available -j`, selects the first available iPhone,
prints its name and UDID, and uploads a zipped result bundle on failure.

The tests cover the empty state and picker button, a completed injected-image
preview, a film change and re-render, double-tap zoom and long-press compare,
the Adjustments and advanced sheets, the film strip, and a TIFF **Share** export
with dismissal of the system activity sheet.  They never tap the Photos export
button and therefore do not request Photos authorization.  The default hanatos2025 backend selection is unchanged: simulator Metal is
used when its device and shaders initialize, otherwise the existing CPU
reference is used. A Mallett2019 request always selects the CPU reference.
No test-only grain sampler or numerical threshold is introduced.

The `empty-state`, `film-picker`, `export.panel` and `export.share.sheet`
container identifiers use `.accessibilityElement(children: .contain)`, as do the
parameter sheets, so a container cannot replace its descendants' identifiers in
the accessibility tree. The TIFF menu step prefers `export.format.tiff`; if a
Simulator exposes only the opened Menu's buttons, it taps the button labelled
`TIFF` (`ExportFormat.tiff.displayName`) instead. Both paths must leave the
`export-format` menu label containing `TIFF` before the test taps **Share**.

The activity controller's completion handler clears `model.shareItem` on the
main queue, so completing or cancelling an activity also tears down SwiftUI's
sheet state instead of leaving a stale wrapper. The share sheet offers medium
and large detents, leaving a dimmed region that can dismiss it. The UI smoke
test targets UIKit's `ActivityListView` rather than that wrapper and tries, in
order, a Close/Cancel control, a fast downward swipe and a tap in that dimmed
region. These presentation and accessibility behaviours remain Apple-only and
require Simulator CI; no physical-device share-sheet run is claimed here.

For deterministic launches without the Photos picker, the test target supplies
the launch argument `-UITestImage`.  Only that argument activates the bundled
`App/Resources/UITestImage.jpg` (160 × 120, 5,221 bytes, embedded sRGB ICC
profile); ordinary launches still show the empty state.  The injected bytes go
through the same `PhotoDecoder`, `PreviewSession` and Metal/CPU renderer as a
picked JPEG.  Regenerate the deliberately tiny source with Pillow:

```bash
python3 tools/gen_ui_test_image.py
```

These are XCUITests, not Linux tests: Linux cannot compile `App/`, `UITests/`,
SwiftUI/UIKit or Metal.  Simulator CI coverage is not a physical-device run;
device Metal behaviour, real Photos/share interactions, RAW colour accuracy and
large-photo export memory remain unverified here.

## Preview path

1. `PhotosPicker` supplies the selected photo as `Data`. The original bytes and
   metadata are retained so an input-policy change and an export can decode them
   again without reusing the preview's capped pixels.
2. Processed JPEG / HEIC / PNG files use Image I/O to create a thumbnail from the
   **whole source frame**, with EXIF transformation enabled and no crop. Core
   Image / ColorSync then honours the embedded profile and renders to an exact
   1280-pixel long edge as **32-bit floating-point extended linear sRGB**. This
   replaces the old 8-bit sRGB context: wide-gamut components are not silently
   clipped or mistagged before the film engine.
3. The default input policy matrix-converts those unclamped linear-sRGB floats
   to linear ProPhoto RGB. Native explicit sRGB instead retains linear sRGB.
   The hold-to-compare display image alone is encoded and clamped to sRGB.
4. `PreviewSession` starts at Kodak Portra 400 × Portra Endura.  Its bottom-strip
   catalogue contains all 20 camera films; selecting one chooses its `targetPrint`,
   or direct scan for a slide.  The adjustments sheet offers all eight print media
   and direct scan for negatives.  Each render builds fresh parameters through
   `StockCatalog.pipelineParams`, which starts with AE off, applies the stock
   digest and preserves `GrainSampler.fast`. AE/metering, EV, grain,
   halation and `PhotoInputSettings` are then reapplied, so a look change does
   not discard either physical or input adjustments.
5. Look, physical-adjustment and input-setting changes are debounced for
   **200 ms**. Each photo/look/adjustment/input change invalidates the previous
   generation; only the newest completed render can be published. WB / input
   colour changes also re-decode the retained original bytes before rendering.
   The injected session scheduler is tested on Linux without sleeps.
6. For `hanatos2025`, the app creates `MetalBackend(device:)` from
   `MTLCreateSystemDefaultDevice()`. A missing device, a failable initializer
   result, or a non-nil `initializationError` selects `CPUBackend` instead.
   `FilmRenderPlan.supportsRGBToRawMethod` is checked **before** Metal device
   creation: `mallett2019` always selects `CPUBackend`, and an unknown method
   also takes that route so `FilmPipeline` can reject it loudly. Thus a
   Mallett request never reaches `FilmRenderPlan.build` or accidentally runs
   the hanatos2025 kernels. Backend creation and rendering happen off the main
   actor. A render error is shown in the view rather than crashing the app.
7. The encoded-sRGB output is clamped to display bytes and shown letterboxed above
   the compact bottom film strip.  Press/hold displays the original scaled photo;
   releasing restores the grade.

### Pinch, pan, compare and zoom detail

The main preview supports **1×–8×** anchored pinch zoom (`MagnifyGesture`).
Fit (1×) is the minimum. Dragging pans only above 1×, and the shared geometry
clamps both axes so no image edge can be dragged inside the viewport; an axis
that still fits remains centred. A double tap (`SpatialTapGesture`) animates to
2× around the tapped location, or back to fit when already zoomed. Choosing a
new photo immediately restores fit. The `preview.image` accessibility
identifier, label, zoom value and gesture hint are attached to the main image;
the transient detail overlay is accessibility-hidden.

A 350 ms long press still reveals the original, at 1× and while zoomed, with
the same scale and offset as the grade. Releasing restores the grade. Pinch,
pan, double tap and the sequenced long-press/drag compare gesture are composed
on one clipped viewport. Starting pinch or pan cancels compare; a drag large
enough to pan also cancels a pending long press, and once compare is held its
original is not replaced by the detail overlay.

At **2× or more**, gesture end starts a separate **300 ms** zoom-detail
debounce. `PreviewZoomGeometry` maps the visible aspect-fit viewport (including
letterboxing and pan) to an EXIF-upright integer source crop. The app decodes
that crop from the retained original bytes through the same Image I/O /
CIRAWFilter and floating-point ColorSync policy, renders it at the display
pixel density with a **2048 px long-edge cap**, and places it over the exact
source rectangle. The normal 1280 px preview remains underneath while decoding
and rendering, and remains the fallback if detail rendering fails. A separate
zoom generation cancels stale work on every transform, photo, look, input or
border change. RAW detail can still require a full-sensor demosaic internally;
only the floating-point output bitmap and engine render are crop-sized.

The detail render uses the existing Metal/CPU preview backend and the frozen
whole-preview auto-exposure metering, never a newly metered crop. A virtual
whole-frame reference size and `ExportSpatialPolicy.parametersForTile` preserve
physical pixel size at the higher sampling density. No engine source, grain
sampler or numerical gate changes. Detail is deliberately disabled while an
export border is shown, because that framed canvas is not a direct source-photo
rectangle; pinch/pan/compare still work with the scaled base preview.

`PreviewZoomGeometry` is Foundation-only and Linux-tested for scale/offset
clamping, aspect-fit letterboxing, source-edge limits, anchored pinch and double
tap, source/view round trips, integer crop bounds and the 2048 px cap. SwiftUI
gesture behaviour, Core Image crop orientation, actual detail sharpness and
Metal execution are not exercised by those Linux tests.

The basic sheet maps AE/metering to `camera.autoExposure` and
`camera.autoExposureMethod`, camera EV to `camera.exposureCompensationEV`, grain/halation
toggles to their `active` fields, and halation amount to
`filmRender.halation.halationAmount`.  Grain strength is a dimensionless physical
particle-area scale: every digested `filmRender.grain.particleScale[channel]` is
multiplied by the control value.  Thus 1.0 preserves the digest exactly and 1.5
makes every channel's effective particle area 1.5×; base particle area, channel
ratios and sublayer ratios are unchanged.  It is not a post-process noise layer.  No extra
colour curves or advanced parameter dump is present. The same sheet has a small
**Input** section for the detected kind, decoder/fallback status, WB and input
colour space; it is not the full advanced parameter panel.

## Auto exposure across preview and export

The basic **Camera** section offers an Auto exposure toggle (default **off**)
and seven upstream methods, defaulting to `center_weighted`. These settings
travel in `PreviewAdjustments`, invalidate the same debounced generation as EV,
and survive look/photo changes. Resetting basic adjustments restores AE off.
The advanced panel lists the two controls as basic-sheet-owned, not unavailable.

`AutoExposure.resolve(params:meteringImage:)` freezes a measured EV and returns
parameters with AE disabled. Its `apply(to:)` scales **input RGB before CCTF
decoding**. AE is never folded into camera compensation or print-balance grey.
Both the preview and export use this result with either rendering backend.

The App's canonical metering frame is the colour-managed **1280 px preview
decode**. The meter still reduces that frame to at most 256 px. Export decodes
the original at full resolution for rendering, but meters the preview input
once before processing any tile. If an export starts while changed WB/input
settings are still rendering, it re-decodes the preview with the export
request's immutable input settings first. Every tile and CPU fallback receives
the same frozen RGB scale; none measures a cropped tile. This deliberately
preserves the displayed exposure rather than separately metering a differently
resampled full-resolution decode. Standalone CPU/Metal engine calls instead
meter the complete image supplied by their caller, as upstream does.

The image-independent `FilmRenderPlan` rejects unresolved AE, including a
caller-mutated plan at execution. The Metal `render(image, params:)` entry point
resolves AE on the CPU before building the plan. There is no GPU metering kernel.

## The advanced parameter panel

The whole parameter surface of the engine is exposed in its **own sheet**, opened
from the last section of the Adjustments sheet.  Nothing of it is on the main
film-strip screen, and it does not replace the basic EV / grain / halation
controls.

The advanced `.sheet` is attached to the Adjustments sheet's own
`NavigationStack`, not to `ContentView`: dismissing **Close** therefore returns
to Adjustments instead of attempting a second presentation from the main view.
Both `advanced.panel` and `adjustments.sheet` are identifiers on accessibility
containers using `.accessibilityElement(children: .contain)`, rather than on a
`Form`, so XCUITest can find them without hiding their toolbar buttons. If a
share-only export finishes while either parameter sheet is open, its share item
is retained and the activity sheet is deferred until both are closed. Linux
validation of this fix is Swift parsing only; nested presentation and the
accessibility tree require macOS/iOS Simulator CI, with no device run claimed.

### The catalog

`LightSufferPreview.AdvancedParams.catalog` mirrors the upstream presentation
manifest (`spektrafilm_gui/param_manifest.py`): the dotted path of a parameter is
the key, and every path of the manifest is listed **exactly once** — the 107
declared parameters plus the eleven of the second diffusion group (the camera
and the enlarger share the same point spread function), i.e. **118 paths**.

The inventory (tested in `AdvancedParamsTests`):

| Bucket | Count | Meaning |
|---|---|---|
| applied | **92** | the panel writes the value into the Swift `PipelineParams` |
| basic sheet | 6 | camera EV, auto exposure, metering method, grain activity, halation activity and amount: the Adjustments sheet is applied **after** the overrides and always wins |
| look | 3 | `selection.film_stock`, `selection.print_paper`, `io.scan_film`: the film / print selection of the main screen owns them |
| input policy | 2 | `io.input_color_space`, `io.input_cctf_decoding`: the Input section owns them |
| locked | 1 | `io.output_color_space`: the engine always encodes the output with the sRGB transfer function, and the display and the export of the app are sRGB |
| unported | 14 | the viewer / workflow parameters of the upstream GUI |

The groups of the panel are the groups of the manifest: **Couplers, Halation,
Grain, Glare, Preflash, Camera, Camera diffusion, Enlarger, Enlarger diffusion,
Scanner, Chemistry, Input gamut, Output gamut, Settings, Film rendering** (the gamma of the
density curves of the negative), **Film and print** and **I/O policy** (the rows
owned by another sheet), plus the unavailable group **Viewer and workflow**.

The eight **Chemistry** controls map to
`printRender.densityCurvesMorph`: enable, global gamma, fast-layer gamma,
mid/slow-layer gamma, R/G/B gamma and developer exhaustion. Gamma controls
multiply together; exhaustion blends the normal and matched Gumbel CDFs,
with one center offset per channel preserving density at zero log exposure.
Defaults are enabled with all gammas at 1 and exhaustion at 0, reproducing
the previous fitted curves exactly for bundled profiles. Direct scans bypass
print chemistry. Curve preparation is shared by CPU and Metal plans; the
stock black/white reference curves are never morphed.

### The apply order

`PreviewLook.pipelineParams(for:adjustments:inputSettings:advancedOverrides:)`
applies, in this order:

1. the **stock digest** (`StockCatalog.pipelineParams`: the digest, the
`autoExposure == false` starting policy and the default `GrainSampler.fast`),
2. the **advanced overrides** of the panel, written on top of the digested
   parameters,
3. the **basic adjustments** of the Adjustments sheet, so that the sheet wins
   for the six controls it owns.  The grain strength stays a multiplier of the
   (possibly overridden) `filmRender.grain.particleScale`,
4. the **input policy** (`PhotoInputSettings.apply`), which writes the I/O tags
   only: an unsupported colour-space name is converted or refused there, never
   tagged by the panel.

An override is an **absolute** value: it replaces the digested value of the
field, it is not a multiplier of it.  A missing path keeps the digested value.

The engine digests the parameters a **second** time when the pipeline is
created (`FilmPipeline.init`).  That digest is idempotent and non-destructive:
a value that still holds the upstream default is replaced by the stock
specific one.  An override that sets a stock specific field (the DIR coupler
gammas, the halation strength, the width of the first bounce) to exactly the
upstream default is therefore replaced by the value of the stock.

The overrides are a snapshot: `PreviewSession`, `PreviewRenderRequest`,
`ExportRequest` and the view model all carry the same `AdvancedOverrides`, so
the export is the same grade as the preview.  A change of the overrides
invalidates the session generation like any other adjustment; a change of the
look **keeps** them and re-applies them on the fresh digest of the new look; a
change of the photo keeps them too (only the input settings are reset).

### The reset

The **Reset all** button of the panel (and the per-section **Reset**) *clears
the overrides*: the next render is the digested look, the basic adjustments and
the input settings, with no advanced override.  It is **not** a wipe to the
zero-initialised defaults of the structs, which would discard the digest of the
stock.  After a global reset the parameters are exactly the baseline, with
`GrainSampler.fast` and the current basic/input settings. AE is off for a fresh
session, but clearing advanced overrides does not change the basic AE toggle.

### What is not offered

Nothing that the engine does not support is offered as if it worked:

- the advanced **spectral upsampling** control offers `hanatos2025` and
  `mallett2019`. Both are implemented by `FilmPipeline`; Mallett preview,
  zoom-detail and export rendering use the CPU fallback because plans/Metal
  implement hanatos2025 only;
- the **viewer / workflow** group is shown disabled: these controls have no
  App implementation yet;
- the **input gamut compression** only offers `xy` (`oklch` is not ported: the
  engine would pass the input through unchanged);
- the **output gamut compression** only offers `cam16ucs` and `off` (any other
  name makes the engine throw);
- the **film, the print medium and the direct scan** stay on the main screen,
  and the **input colour space** stays in the Input section: the panel shows
  them read-only, with a cross-reference;
- the **unsharp mask** of the scanner is the two fields of the engine
  (`unsharpMaskSigma` and `unsharpMaskAmount`), not a single slider that would
  be dropped;
- the **enlarger illuminant** only offers the bundled illuminants, and the
  neutral print filters of the digest stay the ones of the default illuminant
  of the stock.

`FilmPhysics.RGBImage.data` is **row-major interleaved `RGBRGB…`**, not planar.
The default pipeline contract is linear ProPhoto RGB input
(`inputCCTFDecoding == false`) and encoded sRGB output
(`outputCCTFEncoding == true`).  The app therefore does not apply another
transfer function to the rendered output.

There is no second LUT renderer.

## RAW, white balance and input colour space

### Detection and scene-linear decode

`LightSufferPreview.PhotoKind` provides Linux-testable detection from a UTI /
type identifier, filename extension and magic bytes (JPEG `FF D8`, PNG's
signature, HEIC `ftyp`, and little-/big-endian TIFF signatures). `dng` is the
model's RAW/DNG category; common camera-RAW extensions and TIFF signatures are
only **candidates**. On iOS the decoder also checks the actual Image I/O
container UTI, DNG/RAW metadata and `UTType` conformance to `rawImage`.

Ordinary JPEG and PNG stay on Image I/O. HEIC is probed because ProRAW can be
HEIC-wrapped. Any RAW hint must be validated by `CIRAWFilter`; an Apple DNG is
reported as ProRAW, as is a HEIC accepted by the RAW decoder. If a file looked
like RAW but `CIRAWFilter(imageData:identifierHint:)` cannot open it, or cannot
produce an output image, decoding fails with a visible error. It never silently
falls back to an 8-bit Image I/O interpretation of a Bayer / ProRAW file.

The iOS 17 RAW decode uses only APIs available since iOS 15:

- EXIF `orientation`, `nativeSize`, and `scaleFactor` (capped at 1; the preview
  still finishes at the existing exact 1280 px long edge);
- `exposure = 0`, `baselineExposure = 0`, `shadowBias = 0`, `boostAmount = 0`,
  `localToneMapAmount = 0`, `contrastAmount = 0`, `detailAmount = 0`, and
  `extendedDynamicRangeAmount = 0`;
- `boostShadowAmount = 1` (inert with zero boost), draft mode off and gamut
  mapping off;
- floating-point `.RGBAf` output through `CIContext` into extended linear sRGB,
  followed by the unclamped conversion to the selected engine input.

Thus boost / automatic baseline brightening, global and local tone curves,
local contrast/detail enhancement and EDR are disabled as far as the iOS 17 API
permits. Export repeats this decode at
`scaleFactor = 1` and full native size, subject to the existing 400 MP guard.

### WB modes and the iOS approximation

The four upstream modes are exposed for RAW / ProRAW / DNG. The constants match
`utils/raw_file_processor.py` exactly: daylight is **6504 K**, tungsten is
**2850 K**. Defaults are as-shot, custom temperature 6504 K and tint 1.0.

- **As shot** leaves CIRAWFilter's metadata-derived neutral properties untouched,
  the iOS counterpart of LibRaw `use_camera_wb`.
- **Daylight** sets `neutralTemperature = 6504` and `neutralTint = 0` at demosaic
  time. This approximates LibRaw's daylight-balanced default output; no extra
  adaptation is applied.
- **Tungsten** sets 2850 K / tint 0, and **custom** sets the chosen temperature
  and mapped tint at demosaic time. These are iOS approximations of upstream's
  daylight-balanced base followed by colour-science chromatic adaptation in
  linear ACES; CIRAWFilter is not LibRaw and no exact parity is claimed.
- Upstream tint is a multiplicative green-channel scale. The custom control
  keeps that meaning (1.0 is neutral) and maps it to Core Image's conventional
  green–magenta `neutralTint` with `(1 − greenMultiplier) × 150`, clamped to the
  documented −150…150 range. Positive Core Image tint is treated as magenta.
  Daylight / tungsten use tint 0. The typed properties are the iOS 17 interface
  to the RAW keys `inputNeutralTemperature` / `inputNeutralTint`.

For JPEG / HEIC / PNG the WB picker is disabled with **“White balance applies to
RAW files”**; as-shot is the baked-WB no-op and the app does not apply an
untested adaptation to processed images. Selecting a new photo resets input
settings to as-shot + automatic colour, so a processed photo cannot inherit the
previous RAW photo's WB. Look and physical-adjustment changes preserve the
current input settings.

### Engine-supported spaces and visible fallback

The Input section offers **embedded / automatic**, **sRGB**, **DCI-P3**,
**Display P3**, **Adobe RGB**, **BT.2020**, **ProPhoto RGB**, and **ACES2065-1**
(the longer upstream labels Adobe RGB (1998) and ITU-R BT.2020 are accepted by
the policy as aliases).

`FilmPhysics.RGBColourspace.named` still implements only **sRGB** and **ProPhoto
RGB**. No new engine colour spaces are claimed or passed through:

- automatic / embedded converts to linear ProPhoto RGB, tagged
  `inputColorSpace = "ProPhoto RGB"`, `inputCCTFDecoding = false`;
- explicit ProPhoto uses the same linear-ProPhoto tags;
- explicit sRGB converts to **linear sRGB**, tagged `"sRGB"` + CCTF decoding off
  (not encoded sRGB with CCTF on);
- the other five names are colour-managed to linear ProPhoto RGB through the
  Core Image / ColorSync + matrix path and tagged ProPhoto + CCTF off. The Input
  section reports, for example, **“Display P3 is converted to linear ProPhoto
  RGB; the engine has no native Display P3.”** An unknown name is an error.

`PreviewLook.pipelineParams` and the export request write only these supported
I/O tags. They do not alter the stock digest, camera auto-exposure policy or
grain sampler. The default remains linear ProPhoto + `.fast` + auto-exposure off.

## Full-resolution export

The preview is capped at a 1280-pixel long edge; the export is **not**.  The
export decodes the original source bytes again with
`PhotoDecoder.decodeFullResolution` (no cap, the only guard is the 400 MP safety
limit of `FramedImageRenderer.checkSize`) and renders the **whole** frame. The
export request's immutable `PhotoInputSettings` snapshot drives that decode, so
RAW demosaic, WB and input colour conversion are the same policy as preview—not
a second decode of the 1280 px input.

### The pipeline

`ExportPipeline.run` is the single entry point; it runs entirely off the main
actor.

1. `ExportRequest` is an immutable snapshot of the look, the adjustments, the
   border, the format (JPEG by default, with HEIC and TIFF available), the
   lossy quality (0.92, ignored for TIFF), the EXIF orientation and the input
   settings of the source.
   `pipelineParams()` reuses `PreviewLook.pipelineParams`, so the export is the
   **same** grade and input-space tagging as the preview, with the **fast**
   grain sampler (`GrainSampler.fast`).
2. `ExportSpatialPolicy.requiredOverlap` computes, on the **full** frame, the
   overlap the spatial effects of the engine need (the three-sigma radius of
   the FIR Gaussians, an eight-sigma apron for the recursive Young–van Vliet
   Gaussians and the eight-decay-constant budget of the exponentials).
3. `ExportTilePlanner.plan` covers the frame with tiles.  The **interiors** of
   the tiles partition the frame exactly — every pixel is rendered once — and
   the overlap is discarded, so the grade has no gap and no seam.
4. Every tile is cropped out of the full-resolution linear engine-input image
   (ProPhoto by default / after fallback, or linear sRGB for native sRGB),
   rendered with `ExportSpatialPolicy.parametersForTile` (which scales the film
   format of the tile so that the physical size of a pixel is the one of the
   full frame) and cropped back to its interior with `tile.cropX`/`tile.cropY`.
   The tiles are stitched with `ExportImageBuffer` in the interleaved
   `RGBRGB…` layout. JPEG/HEIC quantize to UInt8 as before; TIFF instead packs
   the already encoded-sRGB tile floats to UInt16 before cropping/stitching.
5. The stitched frame is framed by `FramedImageRenderer.renderFull`: the border
   only adds margins around the picture.  The picture is **never cropped and
   never resampled** to make room for a border.
6. `ExportImageEncoder` writes JPEG, HEIC or TIFF. The pixels are already
   EXIF-upright, so every orientation tag is reset to **1** and the other
   metadata groups (EXIF, GPS, IPTC, …) are carried through for every format;
   only the dimensions and the read-only container keys are regenerated. TIFF
   uses `public.tiff`, the `.tiff` extension, `image/tiff`, and TIFF compression
   tag **5 (LZW)**. It never receives
   `kCGImageDestinationLossyCompressionQuality`.
7. The encoded bytes are also written to an app-owned directory below
   `FileManager.default.temporaryDirectory`, under a name such as
   `LightSuffer-Kodak-Portra-400-20261202-143005.tiff`. Starting the next
   export removes old files from that app-owned directory only.
8. **Export** sends the actual encoded data to `PhotoLibraryWriter`, which saves
   it with **add-only** authorization (`PHAccessLevel.addOnly`,
   `requestAuthorization(for: .addOnly)`, `PHAssetCreationRequest`). The app
   never asks for read access. TIFF is submitted as `public.tiff`; Photos
   refusal/failure is shown as an error and never triggers a silent conversion.
   **Share** instead skips Photos entirely and opens a
   `UIActivityViewController` for the temporary file URL. It therefore needs no
   Photos permission. Every successful destination also leaves a **Share
   exported file** `ShareLink`, so a saved Photos export can be shared again
   without rerendering or another authorization request.

### TIFF precision and sharing

TIFF is a **16-bit-per-component, encoded-sRGB RGBA** export, including when a
border is selected: `CGImagePixels` creates a 16-bit sRGB CGImage and
`FramedImageRenderer` chooses a matching 16-bit canvas rather than quantizing
the grade through its 8-bit JPEG/HEIC canvas. The engine output already has the
sRGB transfer function applied, so packing does not apply it a second time.
Finite out-of-range components clamp at this output boundary and values round
to the nearest UInt16. NaN and either infinity throw
`SRGB16PixelBufferError.nonFiniteComponent`; no non-finite component is skipped,
replaced or masked in this new path. JPEG and HEIC retain their existing 8-bit
path and 0.92 lossy-quality policy.

`ExportShareFile` supplies Linux-tested POSIX timestamp naming, path-safe film
names, encoded-byte preservation and old-file cleanup. The actual activity
controller receives a file URL—not a reconstructed UIImage—so the receiving app
gets the encoded metadata, filename, extension and image type. The accessibility
identifiers include `export.share`, `export.share.completed` and
`export.format.tiff` (as well as the corresponding dynamic identifiers for the
other formats).

Linux tests verify these platform-neutral policies and the UInt16 crop/stitch
and packing operations. They do **not** run Image I/O, verify a TIFF's encoded
LZW/bit depth with a decoder, submit TIFF to Photos, build SwiftUI/UIKit, or
exercise a real share sheet. Those Apple-only paths still require Xcode and
device/Simulator acceptance.

### The device budget

The tile budget comes from the device:

```
working set = clamp(0.25 × device.recommendedMaxWorkingSetSize, 64 MiB, 512 MiB)
tile pixels = working set ÷ 192 bytes per pixel
tile side   ≤ 16384 px                (the dimension of a 2D texture of the Metal feature set)
```

The 192 bytes per pixel are a pessimistic estimate of the whole working set of
one rendered tile (about a dozen pooled RGB float buffers of 12 bytes per
pixel, the input, the read-back of the output and the CPU side copies).  A
frame that fits both limits is rendered in **one pass**; a bigger frame is
rendered with the overlapped tiles of the planner.

The Metal port of the engine is preferred for `hanatos2025`
(`MetalBackend(device:)` with a device, a non-nil backend and no
`initializationError`, the same rules as the preview). `ExportBackend` receives
the resolved parameters before it chooses a backend. When
`FilmRenderPlan.supportsRGBToRawMethod` is false (`mallett2019`, or an unknown
name that the CPU will reject), it creates `CPUBackend` immediately and never
calls `FilmRenderPlan.build` / Metal. The CPU reference is also used when there
is no Metal device, and as the last resort when the GPU cannot run a hanatos
tile. All tiles of one export therefore use the requested method; there is no
silent hanatos substitution.

### The cancellation

`ExportCancellation` is checked between the stages and between the tiles.  A
render that is already running may finish; its result is then discarded.  A
newer export cancels the previous one (the generation discipline of the
preview), and a new photo cancels the running export.  The export runs on the
snapshot of the look, physical adjustments and input settings of the moment it
was started: a later change of the look does not modify the file that is being
written.  The cancel
button stops the export before the request of the photo library is submitted.

### The borders

The border painter is the vendored `Sources/FrameCore` of
`lightsuffer-border-mac` @ **f6de465**; it is used unchanged.

The export offers the six styles of `ExportRequest.offeredBorderStyles`, with
the names of `BorderStyle.displayName`: 无边框 (none), 120 胶片 (film120),
不规则细黑边 (edgeBlackThin), 不规则细白边 (edgeWhiteThin), 不规则黑边
(edgeBlack) and 不规则白边 (edgeWhite).  The preview shows the same border with
`FramedImageRenderer.renderPreview(photo:sourceSize:style:stockName:)`: the
layout is computed from the size of the **full** frame, so the border of the
preview has the proportions of the border of the export, while the film grade
itself stays the existing 1280-pixel preview render.

The advanced parameter panel of the previous section is part of this slice: the
118 paths of the upstream manifest are catalogued, the 92 that the panel
applies are written into the engine, and the others are shown read-only or
disabled, with their reason.

Linux tests cover file-kind hints / magic bytes, WB constants and mapping,
engine-tag / fallback policy, settings preservation and generation invalidation.
They also cover the advanced panel: the catalog (every applied path maps to a
real `PipelineParams` field, the unported paths are listed and never applied),
the inventory, the defaults of a fresh session, the apply order, the reset and
the guards of the unported algorithms.
They do **not** execute CIRAWFilter, ColorSync, Metal or SwiftUI and do not
verify a real device. `Mallett2019Tests` validates the CPU engine against
upstream on Linux, but the App's new backend-selection branches and SwiftUI
choice control require macOS/iOS build and Simulator/device acceptance. No
preview ΔE or RAW colour accuracy has been measured on a device in this step,
and the SwiftUI sheet of the advanced panel has not been exercised on a device
either. The new pinch/pan/double-tap/compare composition,
Core Image crop orientation and zoom-detail overlay likewise require macOS/iOS
build and device or Simulator acceptance; this Linux step verifies only their
platform-neutral geometry.

### Local acceptance (2026-11-13)

- macOS Release suite: 193 tests, zero failures, one timing test skipped
  because `RUN_TIMING` was not enabled. Actual Metal parity and grain tests ran.
- The iOS Simulator App target builds unsigned with Xcode 16.2.
- On iPhone 16 Pro / iOS 18.3 Simulator, the Camera sheet starts with AE off
  and metering disabled; enabling AE enables all seven choices, and selecting
  Highlight Weighted updates the control. This was a no-photo UI smoke check,
  not an interactive photo render/export or a physical iPhone test.
- GPU/CPU AE parity and whole-frame/tiled exposure are tested at the engine
  seams. CIRAWFilter accuracy, permission flows and large-photo export memory
  still need device acceptance.
