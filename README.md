# light suffer胶片 — iOS 版

An iOS app that is a **full port of the [spektrafilm](https://github.com/andreavolpato/spektrafilm)
physical film-simulation engine**: a real spectral simulation of shooting a
negative film, developing it, printing it on paper and scanning the print
back — not a set of baked LUTs.

> film modeling powered by spektrafilm

---

## Status

**P3 (the Metal port) is on `main`; P4 App shell is in progress with the interactive catalogue, the basic physical adjustments and the full-resolution export.**

| Phase | Scope | State |
|---|---|---|
| P1 | `FilmPhysics`: pure-Swift port of the spektrafilm pipeline (CPU reference), validated tap by tap against the Python engine | **in progress** (slices 1, 2 and 4 ported: profile loading, the hanatos 2025 and Mallett–Yuksel 2019 spectral upsampling methods and the whole camera → print → scan chain, negative development with DIR couplers, enlarger printing, print development, scanning, the cam16ucs gamut compression, the whole stock catalogue and CPU auto exposure (all seven metering methods) — parity with the Python engine, mean ΔE2000 ≈ 0.0021 on the original slice 2) |
| P2 | Spatial effects (halation, grain, DIR-coupler diffusion, diffusion filters, glare, blur, unsharp) | **in progress** (slice 5 ported: the highlight boost, the in-emulsion scatter, the back-reflection halation, the DIR-coupler diffusion, the four diffusion-filter families, the lens blurs and the unsharp mask — parity with the Python engine, mean ΔE2000 ≈ 0.0011. The **grain** and the **glare** are ported in slice 6 and validated statistically against the upstream) |
| P3 | Metal port of the engine, parity-tested against the CPU reference | **on `main`** (`FilmPhysicsMetal`): the hanatos2025 render plan, the pure-Swift plan evaluator and its `Float32` specification, 28 Metal kernels (the whole per-pixel chain, the spatial effects, the grain and the glare) and the `MetalBackend`, with macOS Metal CI. Mallett2019 is CPU-only and is rejected by plans/Metal rather than substituted with hanatos2025 |
| P4 | SwiftUI app shell | **in progress**: iOS 17, EXIF-upright whole-frame 1280 px preview, Metal with CPU fallback, hold-to-compare, 1–8× pinch zoom with edge-clamped pan and animated double-tap, plus a debounced visible-source crop detail render (display density, 2048 px cap) over the standard-preview fallback. New photos reset zoom; compare keeps the zoom/pan transform. Includes all 20 films, eight print media / direct scan, and physical EV / grain / halation controls. Default: Portra 400 × Portra Endura. **Auto exposure** is optional (default off), with seven metering methods: CPU metering scales RGB before Metal or CPU rendering. Export uses the same preview metering input once for all tiles and backend fallbacks. JPEG / HEIC / PNG use floating-point ColorSync input; RAW / ProRAW / DNG use scene-linear CIRAWFilter with as-shot / daylight (6504 K) / tungsten (2850 K) / custom WB. Only sRGB and ProPhoto RGB are engine-native; the other five input-space names report conversion to linear ProPhoto. Export decodes original bytes, renders the whole frame with device-budgeted tiles, writes 8-bit JPEG / HEIC or 16-bit LZW TIFF with upright EXIF, and offers six borders. Export saves with add-only authorization; Share uses a named temporary file and the system share sheet without Photos permission, and completed exports retain a ShareLink. The advanced sheet lists 118 paths: 92 applied (including all eight print chemistry controls), 6 owned by the basic sheet, 6 externally owned, and 14 unavailable (upstream GUI workflow). Overrides precede basic adjustments; reset clears overrides and preserves the digest and basic settings. Real-device RAW accuracy, UI/share interactions, TIFF Photos acceptance and export memory remain unverified |
| P5 | Release | not started |

See [`docs/PLAN.md`](docs/PLAN.md) for the full plan and [`docs/APP.md`](docs/APP.md)
for the app-shell build and preview colour-space contract.

The engine core (`FilmPhysics`) uses **pure Swift + Foundation only** — no
Metal, no UIKit — so it builds and runs its tests on Linux (the development
box), on macOS and on iOS.

---

## Repository layout

```
Package.swift                     SwiftPM manifest (iOS 17 / macOS 14, Linux friendly)
Sources/FilmPhysics/              pure-Swift physical engine (CPU reference)
  FilmPhysics.swift               version + bundled-resource accessors
  Profile.swift                   profile model + loader (spektrafilm.profiles.io)
  Digest.swift                    the digest of the runtime parameters (params_builder)
  Numerics.swift                  interpolation, geometric mean, normal CDF
  DensityCurves.swift             density curves, the fitted CDF model
  PrintCurvesMorph.swift          coupled gamma and developer exhaustion of the print
  Couplers.swift                  the DIR coupler chemistry
  Spectral.swift                  spectral density and light transmittance
  Enlarger.swift                  the filtered illuminant, the exposure factor
  Printing.swift                  the printing stage
  Scanning.swift                  the scanning stage
  ColorReference.swift            the black / white reference of the print
  Colour.swift                    sRGB, ProPhoto RGB, CIELAB, CIEDE2000
  ColourScience.swift             the colour-science primitives (CAT02/CAT16, RGB ↔ XYZ)
  CAM16.swift                     the CAM16 / CAM16-UCS appearance model
  SpectralUpsampling.swift        hanatos 2025 and Mallett–Yuksel 2019 spectral upsampling
  Filming.swift                   the filming stage (camera image → log exposure)
  AutoExposure.swift              CPU auto-exposure metering and the 256 px preview
  SpatialEffects.swift            the image space filters (separable Gaussian, the
                                  Young & van Vliet IIR, the exponential surrogate,
                                  the unsharp mask)
  DiffusionFilter.swift           the diffusion filters of the camera and of the
                                  enlarger (the four families and their PSF)
  Halation.swift                  the highlight boost, the in emulsion scatter and
                                  the back reflection halation
  Grain.swift                     the grain of the negative (the stochastic
                                  particle model of the upstream)
  Glare.swift                     the veiling glare of the print
  Random.swift                    the seeded random generator and the random
                                  variates (the uniform, the normal, the
                                  Poisson, the binomial, the lognormal)
  GamutCompression.swift          the input and the output gamut compression
  Illuminants.swift               the illuminant spectra and their chromaticity
  NeutralPrintFilters.swift       the neutral print filter database lookup
  ColorFilters.swift              the CMY dichroic filters of the enlarger
  Pipeline.swift                  the slice 1 entry point (Slice1Pipeline)
  FilmPipeline.swift              the slice 2 entry point (FilmPipeline, rgb_in → rgb_out)
  Resources.swift                 the bundled upstream resources (spectra, CMFs, filters)
  FilmRenderBackend.swift         the renderer protocol and the CPU reference backend
  FilmRenderPlan.swift            the precomputed data of a render (the payload of the
                                  GPU buffers, in Float32)
  FilmPlanEvaluator.swift         the pure-Swift evaluation of the plan (the reference
                                  the Metal kernels are validated against)
  FilmPlanEvaluatorFloat32.swift  the Float32 evaluation of the plan: the executable
                                  specification of the Metal kernels
  FilmGrainPlan.swift             the plan of the grain and its pure-Swift reference
                                  (the counter based generator of the GPU path)
  FilmCounterRandom.swift         the counter based random number generator (the GPU
                                  cannot draw from a sequential stream)
  Resources/profiles/             spektrafilm profile JSON (unmodified copies)
    kodak_portra_400.json         film    — CC BY-SA 4.0
    kodak_portra_endura.json       print   — CC BY-SA 4.0
    CHANGELOG.txt                 provenance of the copied profiles
  Resources/spectral/             the packed upstream spectral tables
    irradiance_xy_tc.f16          the hanatos 2025 irradiance spectra (float16)
    mallett2019_basis_srgb.f64    the Mallett–Yuksel sRGB basis (float64, BSD-3-Clause)
    cmfs_cie1931_2deg.f32          the CIE 1931 2° colour matching functions
    illuminants.f32                TH-KG3, D55, D50, D65, T and K75P
  Resources/filters/
    neutral_print_filters.json    the neutral print filter database
  Resources/CHANGELOG.txt         provenance of every bundled resource
Tests/FilmPhysicsTests/           Swift test target
  Fixtures/                       reference fixtures generated from upstream Python
  Slice2ParityTests.swift         whole pipeline parity (rgb_in → rgb_out) + the
                                  tc LUT, the CAM16-UCS model, the gamut compressor
  Mallett2019Tests.swift          exact basis identity, raw and full-pipeline parity,
                                  method selection and plan/evaluator rejection
  AutoExposureTests.swift         all metering methods, preview and AE pipeline parity
  Slice1ParityTests.swift         tap by tap parity with the Python engine
  SpatialParityTests.swift        parity of the spatial effects (the halation, the
                                  highlight boost, the DIR coupler diffusion, the
                                  diffusion filters, the lens blurs, the unsharp
                                  mask) and of the image space helpers
  GrainStatisticsTests.swift      the statistical validation of the grain of the
                                  negative (the summary statistics against the
                                  upstream, the determinism, the timing)
  GlareStatisticsTests.swift      the statistical validation of the glare of the
                                  print (the summary statistics against the
                                  upstream, the determinism)
  StatisticsSupportTests.swift    the numerics of the statistical gate
  CatalogParityTests.swift        the whole stock catalogue (148 looks)
  ProfileLoaderTests.swift        the loaded profile vs. the digested fixture data
  ColourTests.swift               sRGB / CIELAB / CIEDE2000 (Sharma test data)
  NumericsTests.swift             the numeric helpers
Sources/FilmPhysicsMetal/         the Metal port of the engine (GPU)
  MetalBackend.swift              the GPU implementation of the renderer protocol
  MetalPlan.swift                 the structures the shaders read, the buffers of the
                                  plan and the builders of the convolution kernels
  Shaders/FilmShaders.metal       the 28 compute kernels (the chain, the spatial
                                  effects, the grain and the glare)
Sources/FrameCore/                the vendored border painter (unchanged)
                                  (lightsuffer-border-mac @ f6de465)
App/                              the Xcode-only SwiftUI application target
  PreviewViewModel.swift          the preview session and the export state
  AdvancedParametersView.swift    the advanced parameter panel (its own sheet)
  PhotoDecoder.swift              Image I/O / CIRAWFilter, WB, colour-managed input and detail crops
  PreviewRenderer.swift           the 1280 px preview and visible-crop detail renders (Metal / CPU)
  ExportOrchestrator.swift        the tiled full-resolution GPU export
  ExportPipeline.swift            decode → plan → render → frame → encode → save / share
  PhotoLibraryWriter.swift        the add-only JPEG / HEIC / TIFF write into Photos
  ExportShareSheet.swift          the file-based UIActivityViewController wrapper
  FramedImageRenderer.swift       the 8-bit or 16-bit border around the untouched picture
  ExportImageEncoder.swift        the JPEG / HEIC / 16-bit LZW TIFF writer and EXIF policy
  Resources/UITestImage.jpg       the tiny sRGB source used only by -UITestImage launches
UITests/                          the LightSufferUITests XCUITest target (macOS/iOS only)
Sources/LightSufferPreview/       the platform-neutral helpers of the app shell
  PreviewGeometry.swift           the EXIF orientation and the preview sizes
  PreviewZoomGeometry.swift       aspect-fit zoom/pan and visible-source crop mapping
  PreviewLook.swift               the catalogue look and the basic adjustments
  AdvancedParams.swift            the catalog of the engine parameters, the
                                  advanced overrides and their apply order
  PreviewSession.swift            the debounced session and its generations
  PhotoInputSettings.swift        photo-kind, WB and input-colour-space policy
  SRGBPixelBuffer.swift           the 8-bit sRGB display buffer and colour contract
  SRGB16PixelBuffer.swift         checked, finite-only UInt16 packing for TIFF
  ExportRequest.swift             the format / bit-depth policy, metadata plan and progress
  ExportShareFile.swift           temporary share filenames, writing and cleanup
  ExportSpatialPolicy.swift       the overlap the spatial effects need
  ExportTilePlanner.swift         the overlapped tiles of the export
  ExportDeviceBudget.swift        the tile budget of the device
  ExportImageBuffer.swift         the crop and the stitch of the tiles
  ExportPlanner.swift             the complete plan of one export
Tests/FilmPhysicsMetalTests/      the Metal test target (macOS only)
  MetalParityTests.swift          the parity of the GPU against the CPU reference and
                                  the timing of a 1024 x 1024 image
  MetalAvailabilityTests.swift    the fallback on the platforms that have no Metal
tools/
  gen_fixtures.py                 regenerates the original slice reference fixtures
  gen_autoexposure_fixtures.py    regenerates the focused CPU auto-exposure fixtures
  gen_ui_test_image.py            regenerates the tiny bundled UI smoke-test JPEG
  README.md                       how to regenerate them
docs/PLAN.md                      project plan and decisions
docs/PORTING.md                   upstream → Swift mapping, TODO list, measured errors
LICENSE                           GPL-3.0-or-later (this repository)
SPEKTRAFILM_LICENSE.txt           CC BY-SA 4.0 for the upstream spektrafilm data
NOTICE                            attribution
```

---

## Running the tests

```bash
swift build        # build the FilmPhysics library
swift test         # run the FilmPhysics test target
```

### iOS UI smoke tests (macOS only)

The XcodeGen project includes `LightSufferUITests` in the `LightSuffer` scheme.
Run the smoke tests on an available iPhone Simulator, without code signing:

```bash
brew install xcodegen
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

The three fast test methods cover the empty state, bundled-image rendering,
film selection, double-tap/long-press gestures, the parameter sheets, and TIFF
sharing (never Photos authorization).  `-UITestImage` injects the 5.1 KB sRGB
JPEG only for test launches; the decoder and Metal-with-CPU-fallback renderer
are the production paths.  See [`docs/APP.md`](docs/APP.md#ui-smoke-tests-macos--ios-simulator)
for coverage, the activity-sheet dismissal policy and image regeneration.
Linux does not compile or run this target.  The new UI tests require macOS CI
or a local Simulator run; no physical-device execution is claimed.

On macOS the `FilmPhysicsMetalTests` target runs as well: it renders the
slice 2, a **42-look slice 4 sweep** and the slice 5 spatial cases on the
GPU.  The sweep prints every one of the 20 films on a rotated print medium
(all eight media are covered), retains the two additional Portra 400/paper
pairings of the old sample, then directly scans every film.  Thirty-eight
of these looks are from the canonical 148-look catalogue; the four printed
slide paths are additional CPU/GPU comparisons because the upstream
catalogue offers those films as direct scans only.  All 42 use the same
6 × 6 fixture, check both outputs for non-finite values and retain the
catalogue's mean ΔE2000 gate below 0.5 (maximum ΔE2000 and per-look
milliseconds are logged diagnostics, not new thresholds).  Each look has a
named XCTest activity and its own error boundary, so one failure does not
stop the sweep.  The GPU tests also check the grain with the statistical
gate of the slice 6 and print the timing of a 1024 × 1024 image (in
release, when `RUN_TIMING=1` is set).  The lines they print start with
`METAL-PARITY`, `METAL-TIMING` and `METAL-PROGRESS`; catalogue timings use
`METAL-PARITY <look> <ms> ms`.  Without a Metal device the tests skip; a
shader that does not compile is a **failure**, not a skip.  Linux neither
compiles nor executes these Metal tests.  The wait of a command buffer is
**bounded** (a GPU that never finishes fails the test instead of hanging
the job), and the diagnostic mode (`FILM_METAL_DIAGNOSTIC=1`) commits every
pass on its own command buffer and prints `METAL-STAGE <kernel> <ms>`.

The test target checks the package scaffold and the bundled profiles, and
validates the ported slices against the reference fixtures:

* `Slice2ParityTests` — the whole pipeline is fed with the **camera image**
  captured from the upstream Python engine and every tap (`log_e_film`,
  `cmy_film`, `log_e_print`, `cmy_print`, `rgb_out`) is compared with the
  reference. Measured: max abs error ≤ 8.6e-07 on the density taps and a
  mean ΔE2000 of ≈ 0.0021 on the scanned image (gate: < 0.5). The test also
  checks the hanatos 2025 tc LUT (max relative error 2.4e-07), the CAM16-UCS
  model (max abs error 2.5e-05, round trip 1.1e-15), the cam16ucs output
  gamut compressor (max abs error 4.8e-08) and the colour matrices.
* `Mallett2019Tests` — the packed basis is compared with upstream by exact
  float64 bit pattern. Nine direct raw cases (Portra 400, Fuji C200 and
  Vision3 200T; linear ProPhoto, linear sRGB and encoded sRGB) cover greys,
  primaries, near-black and out-of-gamut-ish values. Maximum relative error
  is **4.68e-7** (gate 1e-6 relative with the existing 1e-8 absolute floor).
  Two complete 12 × 12 looks have maximum downstream tap error **1.08e-6**
  (gate < 5e-6), mean ΔE2000 **0.00205** and maximum ΔE2000 **0.00799**
  (tight gates: mean < 0.01, max < 0.05). Method selection, unknown-method
  failure, render-plan rejection and both plan evaluators' rejection are also
  covered. Mallett is CPU-only; no Metal parity is claimed.
* `AutoExposureTests` — all seven CPU metering methods plus the unknown-method
  fallback are checked on linear ProPhoto RGB and encoded sRGB against the
  unmodified upstream 256 px preview path (maximum relative EV error
  **3.13e-7**). Full-pipeline AE off / on / +0.75 EV compensation cases match
  `log_e_film` to **≤ 8.57e-7** and `rgb_out` to mean ΔE2000 **≤ 0.00097**;
  the tests also prove that AE does not enter print-balance mid-grey and that
  the AE-off path is bit-identical. Resolved metering feeds the Metal/Float32
  plan without double exposure; unresolved plans are rejected.
* `Slice1ParityTests` — the Swift pipeline is fed with the `log_e_film` tap
  captured from the upstream Python engine and every downstream tap
  (`cmy_film`, `log_e_print`, `cmy_print`, `rgb_out`) is compared with the
  reference. Measured: max abs error ≈ 1e-6 on the density taps and a mean
  ΔE2000 of ≈ 0.0025 on the scanned image (gate: < 0.5).
* `SpatialParityTests` — the deterministic spatial effects (the highlight
  boost, the in-emulsion scatter, the back-reflection halation, the spatial
  diffusion of the DIR-coupler inhibitors, the diffusion filters of the
  camera and of the enlarger, the lens blurs and the unsharp mask) are
  compared with the reference on ten parameter cases (the upstream
  defaults, every effect alone and everything at once). Measured: a mean
  ΔE2000 of 0.00093 – 0.00155 and a max ΔE2000 of 0.0022 – 0.0114 (gates:
  mean < 0.5, tightened to mean < 0.01 and max < 0.05). The image space
  helpers (the FIR and the Young & van Vliet Gaussian, the exponential
  surrogate and the `reflect` boundary) match the reference to ≈ 8e-08.
* `CatalogParityTests` — the whole stock catalogue (the 148 looks of the
  upstream engine) is compared with the reference.
* `ProfileLoaderTests` — the loaded profile data vs. the digested fixture
  data (max relative difference ≤ 1e-6).
* `GrainStatisticsTests` and `GlareStatisticsTests` — the two stochastic
  effects cannot be reproduced bit for bit (the upstream grain draws from
  the legacy NumPy random state, the upstream glare from the *unseeded* one),
  so the port draws from its own seeded generator (xoshiro256\*\*) and the
  validation compares the **summary statistics** of the field of the effect
  (the mean, the standard deviation, the autocorrelation, the correlation of
  the channels and the quantiles) with the ones of the upstream, over 12
  upstream realisations. The gate is honest: the tolerance is the measured
  spread of the upstream times the critical value of a Bonferroni corrected
  Student t test (k = 7.84 over the 836 comparisons of the family, at a
  family-wise false alarm rate of 1 %), with **no relative and no absolute
  tolerance** of its own. Measured: max |z| = 3.80 (the grain against the
  upstream fast samplers) and 3.51 (the glare); the grain of a 1024 × 1024
  image takes 0.92 s in the release build.
* `FastGrainParityTests` — fast-versus-exact raw-sampler, full-field, per-layer and spatial parity against independently tabulated laws (5-SE and finite-sample DKW bounds, with the documented normal-approximation and underflow deltas preserved); `MetalFastGrainParityTests` repeats the raw cases through the real shaders on macOS Metal CI only.
* `FilmPlanEvaluatorTests` — the **render plan** (the precomputed data the
  GPU receives) reproduces the CPU pipeline tap by tap: the plan evaluator
  (in `Double`) is within 2.8e-7 on the density taps and 6.4e-6 of ΔE2000 on
  the output, and its `Float32` form (the executable specification of the
  Metal kernels) is within 5.3e-6 and 0.0046 of ΔE2000. The family covers
  the four cases of the slice 2, the **148** looks of the catalogue of the
  slice 4 and the ten cases of the slice 5. The tolerances are the measured
  maxima times a headroom of at most two (see `docs/PORTING.md` §7.4).
* `MetalSourceTests` — the static analysis of the Metal port: the kernel
  names are unique, every dispatched kernel exists exactly once in the
  shading language, the buffer indices are contiguous, the structures read
  by the shaders have exactly the layout of their Swift counterparts, the
  shading language uses no `double`, no **keyword** as an identifier, only
  the valid Metal attributes, every loop is bounded and the bound of the
  radius of the convolutions is the same on the two sides.  These are
  **static checks of the source**: they are *not* a compilation and *not*
  an execution of the shaders — only the macOS CI (a real Metal device)
  compiles and runs them.
* `GrainCounterTests` — the **counter based** grain (the reference of the
  GPU path, which cannot draw from a sequential stream) is statistically
  indistinguishable from the grain of the CPU reference and from the
  upstream: the worst z-score is 4.37 against the gate of 8.30 (against the
  CPU reference) and 3.59 against the upstream **fast** samplers (the
  algorithm the port reproduces, **no allowance**).  The comparison with
  the upstream **default** samplers (the exact SciPy generators) is
  reported **raw** (11.36: the fast samplers and the exact samplers do not
  draw from the same distribution — the cause is an underflow of the
  upstream fast inversion, `docs/PORTING.md` §3.4) and **adjusted**; the
  **exact** samplers of the port pass the same comparison with **no
  allowance** (5.92).
* `ExactSamplerTests` — the unit tests of the exact samplers of the grain
  (the moments of the exact Poisson and of the exact binomial, and the
  underflow of the upstream fast inversion).
* `ColourTests` — the sRGB transfer function, the CIELAB conversion and the
  CIEDE2000 formula against the published Sharma et al. test pairs.
* `NumericsTests` — the interpolation semantics, the geometric mean and the
  normal distribution function.

See [`docs/PORTING.md`](docs/PORTING.md) for the upstream → Swift mapping,
the list of values that are still taken from the fixtures and the measured
error numbers.

> **Linux note.** The Swift toolchain on the development box needs
> `libncurses.so.6`. If `swift test` fails with
> `error while loading shared libraries: libncurses.so.6`, link the shim
> into the toolchain runtime directory (SwiftPM does not forward
> `LD_LIBRARY_PATH` to the compiler driver):
>
> ```bash
> ln -s /usr/lib/x86_64-linux-gnu/libncursesw.so.6 \
>   "$(dirname "$(readlink -f "$(command -v swiftc)")")/../lib/swift/linux/libncurses.so.6"
> ```

## Regenerating the reference fixtures

The fixtures under `Tests/FilmPhysicsTests/Fixtures/` are produced by running
the **unmodified upstream Python engine**, so they are the ground truth for
the Swift port.

```bash
/workspace/venv-sf/bin/python tools/gen_fixtures.py
/workspace/venv-sf/bin/python tools/gen_autoexposure_fixtures.py
/workspace/venv-sf/bin/python tools/gen_mallett_fixtures.py
```

The upstream data tables the package bundles (the hanatos 2025 irradiance
spectra, the Mallett–Yuksel 2019 sRGB basis, the CIE 1931 2° CMFs, the
illuminant spectra and the neutral print filter database) are packed into the
binary resources of
`Sources/FilmPhysics/Resources/` by:

```bash
/workspace/venv-sf/bin/python tools/pack_resources.py
```

See [`tools/README.md`](tools/README.md) for the details (what is captured, the
parameter cases, the file format and the exact upstream parameters that are
switched off).

---

## Credits and licence

### Physics engine

The physical film-simulation engine in this repository is a **Swift port of
[spektrafilm](https://github.com/andreavolpato/spektrafilm) by Andrea
Volpato**, which is licensed under the **GNU General Public License v3.0
(GPLv3)**. As a derivative work, this repository is distributed under the
**GPLv3** as well — see [`LICENSE`](LICENSE).

The upstream project is the reference implementation of every physical model
used here (spectral upsampling, film exposure and development, DIR couplers,
enlarger printing, scanning) and of the reference fixtures.

### Profile and resource data

The film and print **profile data** copied from spektrafilm
(`Sources/FilmPhysics/Resources/profiles/*.json`), the **spectral resources**
packed from the upstream tables (`Sources/FilmPhysics/Resources/spectral/`,
`Sources/FilmPhysics/Resources/filters/`) and every derivative of them are
licensed under the **Creative Commons Attribution-ShareAlike 4.0
International licence (CC BY-SA 4.0)**, as stated in the upstream metadata
and in [`SPEKTRAFILM_LICENSE.txt`](SPEKTRAFILM_LICENSE.txt) at the root of
this repository. Redistribution must credit the author, link the project,
preserve the licence and stay CC BY-SA 4.0; modifications must be noted (see
`Sources/FilmPhysics/Resources/CHANGELOG.txt`).

If you use these profiles in your work, please cite the spektrafilm project:
<https://github.com/andreavolpato/spektrafilm> (see `CITATION.cff` upstream).

The Mallett–Yuksel sRGB basis is a separate colour-science resource,
copyright 2013 Colour Developers and licensed **BSD-3-Clause**; see
[`COLOUR_SCIENCE_LICENSE.txt`](COLOUR_SCIENCE_LICENSE.txt). Its method/data
citation is Ian Mallett and Cem Yuksel, *Spectral Primary Decomposition for
Rendering with sRGB Reflectance* (2019), <https://doi.org/10.2312/SR.20191216>.

### This repository

* Code (including the Swift port of the physics engine): **GPL-3.0-or-later** —
  [`LICENSE`](LICENSE).
* Bundled/derived spektrafilm profile and spectral data: **CC BY-SA 4.0** —
  [`SPEKTRAFILM_LICENSE.txt`](SPEKTRAFILM_LICENSE.txt).
* Mallett–Yuksel sRGB basis from colour-science: **BSD-3-Clause** —
  [`COLOUR_SCIENCE_LICENSE.txt`](COLOUR_SCIENCE_LICENSE.txt).
* Attribution summary: [`NOTICE`](NOTICE).

---

## Credits

* **spektrafilm** — Andrea Volpato — <https://github.com/andreavolpato/spektrafilm>
  (GPLv3 code, CC BY-SA 4.0 profile data). This app exists because of it.
* **colour-science** — the colour conversions used by the upstream engine and
  reproduced by the port, and the BSD-3-Clause Mallett–Yuksel sRGB basis.
* **Mallett & Yuksel (2019)** — *Spectral Primary Decomposition for Rendering
  with sRGB Reflectance*, <https://doi.org/10.2312/SR.20191216>.
* **hanatos** — the spectral upsampling method and LUTs used by the upstream
  engine.
