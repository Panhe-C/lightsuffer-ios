//
//  MetalParityTests.swift
//  light suffer胶片 — iOS app
//
//  The parity tests of the Metal port: the GPU against the CPU reference.
//
//  The tests run on the machines that have a Metal device (the CI of the
//  project).  When there is no device they are **skipped**; when the shader
//  library does not compile they **fail** (a broken kernel is a bug, not a
//  missing feature).
//
//  The lines the tests print start with `METAL-PARITY` and `METAL-TIMING`,
//  so that the CI logs can be grepped.
//
//  This file is part of a GPLv3 licensed project; see LICENSE at the repo root.
//

#if canImport(Metal)

import XCTest
import Metal
import FilmPhysics
import FilmPhysicsMetal

final class MetalParityTests: XCTestCase {

    // MARK: - The helpers

    /// Prints a line of the progress of the tests.
    ///
    /// The line is written on the **standard error**, unbuffered: the
    /// standard output of a test is block buffered when it is piped (the
    /// log of the CI is a pipe), so a `print` would only reach the log
    /// when the buffer is full — which is exactly what happens when a
    /// test hangs.
    private func progress(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// The Metal backend of the tests.
    ///
    /// - Throws: `XCTSkip` when the machine has no Metal device, and a
    ///   failure when the shader library does not compile.
    private func makeBackend() throws -> MetalBackend {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal not available: no MTLDevice")
        }
        guard let backend = MetalBackend(device: device) else {
            throw XCTSkip("Metal not available: no command queue")
        }
        if let error = backend.initializationError {
            XCTFail("the shader library could not be compiled: \(error)")
            throw error
        }
        return backend
    }

    /// The CIELAB image of an encoded sRGB image, clipped to [0, 1].
    private func labImage(_ rgb: [Double]) -> [LabColour] {
        stride(from: 0, to: rgb.count, by: 3).map { index in
            let clipped = (0..<3).map { channel -> Double in
                Swift.min(Swift.max(rgb[index + channel], 0), 1)
            }
            return Colour.sRGBToLab(clipped)
        }
    }

    /// The mean and the maximum CIEDE2000 between two encoded sRGB images.
    private func deltaE(
        _ reference: [Double], _ produced: [Double]
    ) -> (mean: Double, max: Double) {
        let referenceLab = labImage(reference)
        let producedLab = labImage(produced)
        var sum = 0.0
        var maximum = 0.0
        for index in 0..<referenceLab.count {
            let delta = Colour.deltaE2000(referenceLab[index], producedLab[index])
            sum += delta
            maximum = Swift.max(maximum, delta)
        }
        return (sum / Double(referenceLab.count), maximum)
    }

    /// The maximum absolute difference between two arrays.
    private func maxDifference(_ lhs: [Double], _ rhs: [Double]) -> Double {
        guard lhs.count == rhs.count else { return .infinity }
        var maximum = 0.0
        for index in 0..<lhs.count {
            maximum = Swift.max(maximum, abs(lhs[index] - rhs[index]))
        }
        return maximum
    }

    /// The stages of the chain, in the order of the pipeline.
    ///
    /// The order matters: the **first** stage whose triplet holds a
    /// non-finite value is the stage that produced it.
    private struct ChainStage {
        /// The name of the tap (the name of the log line).
        let name: String
        /// The tap itself.
        let image: RGBImage
    }

    /// Dumps the stages around a non-finite Metal output.
    ///
    /// The diagnostic was added for the chemistry fixture case
    /// `kodak_portra_400/kodak_portra_endura/combined/direct=False/black=True/white=True`
    /// (`rgbOut[0] = nan` on the Metal CI of the runs `46688099869` and of
    /// the commit `4ab7694`).  The chemistry and catalogue sweeps both use
    /// it: every case is watched, because a green run prints **nothing** and
    /// a red run must name the first bad stage of whichever look fails.
    ///
    /// The render is the normal `collectTaps: true` plan entry point
    /// (`MetalBackend.render(_:plan:)`), so the dump sees exactly the
    /// intermediate values the GPU produced.  The dump neither hides the
    /// non-finite value nor changes the ΔE comparison: the assertions below
    /// still fail on the non-finite output.
    ///
    /// - Parameters:
    ///   - taps: the taps of the render.
    ///   - name: the name of the case (it is printed in the log).
    private func dumpNonFiniteChemistryTaps(_ taps: MetalRenderTaps, name: String) {
        let stages = [
            ChainStage(name: "log_e_film", image: taps.logEFilm),
            ChainStage(name: "cmy_film", image: taps.cmyFilm),
            ChainStage(name: "log_e_print", image: taps.logEPrint),
            ChainStage(name: "cmy_print", image: taps.cmyPrint),
            ChainStage(name: "scan_xyz", image: taps.scanXYZ),
            ChainStage(name: "linear_rgb", image: taps.linearRGB),
            ChainStage(name: "post_gamut_rgb", image: taps.postGamutRGB),
            ChainStage(name: "rgb_out", image: taps.rgbOut),
        ]
        let output = taps.rgbOut.data
        let broken = output.indices.filter { !output[$0].isFinite }
        guard !broken.isEmpty else { return }

        /// The triplet of a stage at a pixel.
        func triplet(_ image: RGBImage, _ pixel: Int) -> String {
            let start = pixel * 3
            guard start >= 0, start + 2 < image.data.count else { return "unavailable" }
            return "[\(image.data[start]), \(image.data[start + 1]), "
                + "\(image.data[start + 2])]"
        }

        /// The first stage of the chain whose triplet is not finite.
        func firstBadStage(_ pixel: Int) -> String {
            for stage in stages {
                let start = pixel * 3
                guard start >= 0, start + 2 < stage.image.data.count else { continue }
                if stage.image.data[start..<(start + 3)].contains(where: { !$0.isFinite }) {
                    return stage.name
                }
            }
            return "rgb_out"
        }

        progress(
            "METAL-NONFINITE \(name): \(broken.count) non-finite value(s) in "
                + "rgb_out (the first index is \(broken[0]))"
        )
        for index in broken {
            let pixel = index / 3
            let details = stages.map {
                "\($0.name)=\(triplet($0.image, pixel))"
            }.joined(separator: "; ")
            progress(
                "METAL-NONFINITE \(name): index=\(index) pixel=\(pixel) "
                    + "channel=\(index % 3) value=\(output[index]); "
                    + "the first bad stage is '\(firstBadStage(pixel))'; "
                    + details
            )
        }
    }

    /// Asserts that an encoded RGB result contains no NaN or infinity.
    private func assertFiniteRGB(
        _ rgb: [Double], label: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let firstNonFinite = rgb.enumerated().first { !$0.element.isFinite }
        let detail = firstNonFinite.map {
            " at index \($0.offset): \($0.element)"
        } ?? ""
        XCTAssertTrue(
            firstNonFinite == nil, "\(label): non-finite rgbOut\(detail)",
            file: file, line: line
        )
    }

    /// The mean and the standard deviation of every channel of a field.
    private func channelStatistics(_ field: [Double]) -> [(mean: Double, std: Double)] {
        let channels = 3
        let pixels = field.count / channels
        var result: [(mean: Double, std: Double)] = []
        for channel in 0..<channels {
            var sum = 0.0
            for pixel in 0..<pixels { sum += field[pixel * channels + channel] }
            let mean = pixels > 0 ? sum / Double(pixels) : 0
            var variance = 0.0
            for pixel in 0..<pixels {
                let value = field[pixel * channels + channel] - mean
                variance += value * value
            }
            result.append((mean, pixels > 0 ? (variance / Double(pixels)).squareRoot() : 0))
        }
        return result
    }

    // MARK: - The per pixel chain

    func testPrintChemistryMatchesCPUAndUpstreamIncludingBlackWhiteCorrections() throws {
        let backend = try makeBackend()
        let fixture = try JSONValue.load(named: "chemistry")
        let record = try XCTUnwrap(fixture["image"])
        let image = RGBImage(
            width: try XCTUnwrap(record["width"]?.int),
            height: try XCTUnwrap(record["height"]?.int),
            data: try XCTUnwrap(record.flatDoubles)
        )
        for entry in try XCTUnwrap(fixture["pipelines"]?.arrayElements) {
            let name = try XCTUnwrap(entry["name"]?.string)
            let film = try ProfileLoader.load(stock: try XCTUnwrap(entry["film_profile"]?.string))
            let paper = try ProfileLoader.load(stock: try XCTUnwrap(entry["print_profile"]?.string))
            let params = try makePipelineParams(fixture: entry, film: film, print: paper)
            let pipeline = try FilmPipeline(params: params)
            let cpu = try pipeline.process(rgbIn: image)
            let gpu = try backend.render(image, plan: FilmRenderPlan(pipeline: pipeline))
            let expected = try XCTUnwrap(entry["taps"]?["rgb_out"]?.flatDoubles)
            dumpNonFiniteChemistryTaps(gpu, name: name)
            assertFiniteRGB(cpu.rgbOut.data, label: "CPU \(name)")
            assertFiniteRGB(gpu.rgbOut.data, label: "Metal \(name)")
            let error = deltaE(cpu.rgbOut.data, gpu.rgbOut.data)
            let pythonError = deltaE(expected, gpu.rgbOut.data)
            progress("METAL-PARITY chemistry \(name): CPU mean \(error.mean), max \(error.max); Python mean \(pythonError.mean), max \(pythonError.max)")
            XCTAssertLessThan(error.mean, 0.01, name)
            XCTAssertLessThan(error.max, 0.05, name)
            XCTAssertLessThan(pythonError.mean, 0.01, name)
            XCTAssertLessThan(pythonError.max, 0.05, name)
        }
    }

    func testPrintChemistryMatchesCPUForEveryMediumAndControl() throws {
        let backend = try makeBackend()
        let fixture = try JSONValue.load(named: "chemistry")
        let record = try XCTUnwrap(fixture["image"])
        let image = RGBImage(
            width: try XCTUnwrap(record["width"]?.int),
            height: try XCTUnwrap(record["height"]?.int),
            data: try XCTUnwrap(record.flatDoubles)
        )
        let base = try XCTUnwrap(fixture["pipelines"]?.arrayElements?.first)
        let film = try ProfileLoader.load(stock: "kodak_portra_400")
        var largestMean = 0.0
        var largestMax = 0.0
        for medium in try XCTUnwrap(fixture["curves"]?.arrayElements) {
            let stock = try XCTUnwrap(medium["stock"]?.string)
            let paper = try ProfileLoader.load(stock: stock)
            var params = try makePipelineParams(fixture: base, film: film, print: paper)
            // Start from stock defaults so the new film/paper pair is digested normally.
            params.enlarger = EnlargerParams()
            for entry in try XCTUnwrap(medium["cases"]?.arrayElements) {
                let name = try XCTUnwrap(entry["name"]?.string)
                params.printRender.densityCurvesMorph = try XCTUnwrap(entry["params"])
                    .printCurvesMorphParams()
                let cpu = try CPUBackend().render(image, params: params)
                let gpu = try backend.render(image, params: params)
                assertFiniteRGB(cpu.data, label: "CPU \(stock) / \(name)")
                assertFiniteRGB(gpu.data, label: "Metal \(stock) / \(name)")
                let error = deltaE(cpu.data, gpu.data)
                largestMean = max(largestMean, error.mean)
                largestMax = max(largestMax, error.max)
                XCTAssertLessThan(error.mean, 0.01, "\(stock) / \(name)")
                XCTAssertLessThan(error.max, 0.05, "\(stock) / \(name)")
            }
        }
        progress("METAL-PARITY chemistry 8 media x 12 controls: largest mean \(largestMean), largest pixel \(largestMax)")
    }

    func testAutoExposureMatchesCPUForEveryMethodAndInputTransferFunction() throws {
        let backend = try makeBackend()
        let common = try JSONValue.load(named: "slice2_common")
        let film = try ProfileLoader.load(stock: "kodak_portra_400")
        let paper = try ProfileLoader.load(stock: "kodak_portra_endura")
        for name in ["defaults", "srgb_input"] {
            let fixture = try JSONValue.load(named: "slice2_\(name)")
            var params = try makePipelineParams(fixture: fixture, film: film, print: paper)
            params.camera.autoExposure = true
            let identifier = try XCTUnwrap(fixture["input"]?.string)
            let record = try XCTUnwrap(common["input_images"]?[identifier])
            let size = try XCTUnwrap(record["size"]?.doubles)
            let input = RGBImage(
                width: Int(size[0]), height: Int(size[1]),
                data: try XCTUnwrap(record["data"]?.flatDoubles)
            )
            for method in AutoExposure.methods {
                params.camera.autoExposureMethod = method
                let cpu = try CPUBackend().render(input, params: params)
                let gpu = try backend.render(input, params: params)
                let error = deltaE(cpu.data, gpu.data)
                progress("METAL-PARITY auto-exposure \(name) \(method): mean \(error.mean), max \(error.max)")
                XCTAssertLessThan(error.mean, 0.01, "\(name) / \(method)")
                XCTAssertLessThan(error.max, 0.05, "\(name) / \(method)")
            }
        }
    }

    func testPrecomputedPlanRejectsUnresolvedAutoExposure() throws {
        let backend = try makeBackend()
        let fixture = try JSONValue.load(named: "slice2_defaults")
        let film = try ProfileLoader.load(stock: "kodak_portra_400")
        let paper = try ProfileLoader.load(stock: "kodak_portra_endura")
        let params = try makePipelineParams(fixture: fixture, film: film, print: paper)
        var plan = try FilmRenderPlan.build(params: params)
        plan.params.camera.autoExposure = true
        let image = RGBImage(width: 1, height: 1, data: [0.1, 0.2, 0.3])
        XCTAssertThrowsError(try backend.render(image, plan: plan))
    }

    /// The GPU reproduces the CPU pipeline of the slice 2.
    ///
    /// The four cases of the slice 2 run the whole pipeline from the camera
    /// image; every spatial and stochastic effect is off, so the CPU
    /// pipeline *is* the per pixel chain the GPU computes.
    func testTheGPUReproducesTheCPUChainOfSlice2() throws {
        let start = Date()
        progress("METAL-PROGRESS testTheGPUReproducesTheCPUChainOfSlice2 start")
        defer {
            progress(
                "METAL-PROGRESS testTheGPUReproducesTheCPUChainOfSlice2 end "
                    + "\(Date().timeIntervalSince(start)) s"
            )
        }
        let backend = try makeBackend()
        let common = try JSONValue.load(named: "slice2_common")
        let film = try ProfileLoader.load(stock: "kodak_portra_400")
        let printProfile = try ProfileLoader.load(stock: "kodak_portra_endura")

        for name in ["defaults", "srgb_input", "camera_ev_minus1", "output_gamut_off"] {
            let fixture = try JSONValue.load(named: "slice2_\(name)")
            let params = try makePipelineParams(fixture: fixture, film: film, print: printProfile)
            let inputs = try XCTUnwrap(common["input_images"])
            let identifier = try XCTUnwrap(fixture["input"]?.string)
            let image = try XCTUnwrap(inputs[identifier])
            let size = try XCTUnwrap(image["size"]?.doubles)
            let data = try XCTUnwrap(image["data"]?.flatDoubles)
            let input = RGBImage(width: Int(size[0]), height: Int(size[1]), data: data)

            let cpu = try FilmPipeline(params: params).process(rgbIn: input)
            let plan = try FilmRenderPlan.build(params: params)
            let gpu = try backend.render(input, plan: plan)
            let error = deltaE(cpu.rgbOut.data, gpu.rgbOut.data)
            progress("METAL-PARITY slice2 \(name): mean dE2000 \(error.mean), "
                + "max dE2000 \(error.max), max abs error "
                + "\(maxDifference(cpu.rgbOut.data, gpu.rgbOut.data))")
            XCTAssertLessThan(error.mean, 0.5, "\(name): the mean dE2000 of the GPU")

            // The taps of the chain, one by one.
            let logEFilm = maxDifference(cpu.logEFilm.data, gpu.logEFilm.data)
            let cmyFilm = maxDifference(cpu.cmyFilm.data, gpu.cmyFilm.data)
            let logEPrint = maxDifference(cpu.logEPrint.data, gpu.logEPrint.data)
            let cmyPrint = maxDifference(cpu.cmyPrint.data, gpu.cmyPrint.data)
            progress("METAL-PARITY slice2 \(name): the taps, max abs error: "
                + "log_e_film \(logEFilm), cmy_film \(cmyFilm), "
                + "log_e_print \(logEPrint), cmy_print \(cmyPrint)")
            XCTAssertLessThan(logEFilm, 1e-3, "\(name): log_e_film")
            XCTAssertLessThan(cmyFilm, 1e-3, "\(name): cmy_film")
            XCTAssertLessThan(logEPrint, 1e-3, "\(name): log_e_print")
            XCTAssertLessThan(cmyPrint, 1e-3, "\(name): cmy_print")

            // The GPU against the executable specification of the kernels
            // (the `Float32` plan evaluator): the two must agree to the
            // rounding of the arithmetic.
            let specification = try FilmPlanEvaluatorFloat32.evaluate(plan: plan, rgbIn: input)
            let difference = maxDifference(specification.rgbOut.data, gpu.rgbOut.data)
            progress("METAL-PARITY slice2 \(name): the GPU against the float32 "
                + "specification, max abs error \(difference)")
            XCTAssertLessThan(difference, 1e-3, "\(name): the GPU against the specification")
        }
    }

    /// The GPU reproduces the CPU pipeline for every film of the catalogue.
    ///
    /// The slice 4 fixture holds 148 canonical looks: 16 colour negatives on
    /// eight print media and 20 direct scans.  This sweep runs **42** CPU/GPU
    /// comparisons on its 6 × 6 image: each of the 20 films is printed on a
    /// paper selected by `printMedia[filmIndex % 8]`, then scanned directly.
    /// Portra 400 also retains the two paper pairings of the old four-look
    /// sample.  Thus every film exercises both paths, every print medium is
    /// covered, and every previously tested look remains covered.
    /// The four printed slide looks marked † are additional CPU/GPU parity
    /// cases, not extra looks of the canonical 148-look upstream fixture
    /// (whose slides are direct-scan only).  The other 38 looks are canonical.
    /// The remaining 110 canonical print combinations stay covered by the CPU
    /// and plan-evaluator suites; this test does not claim all 148 on the GPU.
    ///
    /// | Printed look | Direct-scan look |
    /// |---|---|
    /// | `kodak_ektar_100__kodak_ultra_endura` | `kodak_ektar_100__kodak_portra_endura__scan` |
    /// | `kodak_portra_160__kodak_endura_premier` | `kodak_portra_160__kodak_portra_endura__scan` |
    /// | `kodak_portra_400__kodak_ektacolor_edge`, `kodak_portra_400__kodak_portra_endura`, `kodak_portra_400__kodak_2383` | `kodak_portra_400__kodak_portra_endura__scan` |
    /// | `kodak_portra_800__kodak_supra_endura` | `kodak_portra_800__kodak_portra_endura__scan` |
    /// | `kodak_portra_800_push1__kodak_portra_endura` | `kodak_portra_800_push1__kodak_portra_endura__scan` |
    /// | `kodak_portra_800_push2__fujifilm_crystal_archive_typeii` | `kodak_portra_800_push2__kodak_portra_endura__scan` |
    /// | `kodak_gold_200__kodak_2383` | `kodak_gold_200__kodak_portra_endura__scan` |
    /// | `kodak_ultramax_400__kodak_2393` | `kodak_ultramax_400__kodak_portra_endura__scan` |
    /// | `kodak_vision3_50d__kodak_ultra_endura` | `kodak_vision3_50d__kodak_portra_endura__scan` |
    /// | `kodak_vision3_250d__kodak_endura_premier` | `kodak_vision3_250d__kodak_portra_endura__scan` |
    /// | `kodak_verita_200d__kodak_ektacolor_edge` | `kodak_verita_200d__kodak_portra_endura__scan` |
    /// | `kodak_vision3_200t__kodak_supra_endura` | `kodak_vision3_200t__kodak_portra_endura__scan` |
    /// | `kodak_vision3_500t__kodak_portra_endura` | `kodak_vision3_500t__kodak_portra_endura__scan` |
    /// | `fujifilm_pro_400h__fujifilm_crystal_archive_typeii` | `fujifilm_pro_400h__kodak_portra_endura__scan` |
    /// | `fujifilm_c200__kodak_2383` | `fujifilm_c200__kodak_portra_endura__scan` |
    /// | `fujifilm_xtra_400__kodak_2393` | `fujifilm_xtra_400__kodak_portra_endura__scan` |
    /// | `kodak_ektachrome_100__kodak_ultra_endura` † | `kodak_ektachrome_100__kodak_portra_endura__scan` |
    /// | `kodak_kodachrome_64__kodak_endura_premier` † | `kodak_kodachrome_64__kodak_portra_endura__scan` |
    /// | `fujifilm_velvia_100__kodak_ektacolor_edge` † | `fujifilm_velvia_100__kodak_portra_endura__scan` |
    /// | `fujifilm_provia_100f__kodak_supra_endura` † | `fujifilm_provia_100f__kodak_portra_endura__scan` |
    ///
    /// Every look keeps the original catalogue gate (mean ΔE2000 < 0.5);
    /// maximum ΔE2000 and elapsed milliseconds are diagnostics, not new gates.
    /// Both outputs are checked for non-finite values.  An activity and an
    /// error boundary per look ensure that one failure does not hide another.
    /// These Metal executions run only on macOS with a Metal device; Linux
    /// skips them and validates only the platform-independent CPU/plan code.
    func testTheGPUReproducesTheCPUChainOfTheCatalogue() throws {
        let start = Date()
        progress("METAL-PROGRESS testTheGPUReproducesTheCPUChainOfTheCatalogue start")
        defer {
            progress(
                "METAL-PROGRESS testTheGPUReproducesTheCPUChainOfTheCatalogue end "
                    + "\(Date().timeIntervalSince(start)) s"
            )
        }
        let backend = try makeBackend()
        let fixture = try JSONValue.load(named: "slice4_catalog")
        let cases = try XCTUnwrap(fixture["cases"]?.arrayElements)
        XCTAssertEqual(cases.count, 148, "the reference holds the whole catalogue")
        let catalogueIDs = Set(cases.compactMap { $0["id"]?.string })
        let image = try XCTUnwrap(fixture["test_image"])
        let size = try XCTUnwrap(image["size"]?.doubles)
        let data = try XCTUnwrap(image["data"]?.flatDoubles)
        let input = RGBImage(width: Int(size[0]), height: Int(size[1]), data: data)

        struct Look {
            let id: String
            let film: String
            let print: String
            let scanFilm: Bool
            let isCanonical: Bool
        }

        var looks: [Look] = []
        for (index, film) in StockCatalog.films.enumerated() {
            let paper = StockCatalog.printMedia[index % StockCatalog.printMedia.count].stock
            var printMedia = [paper]
            if film.stock == "kodak_portra_400" {
                // Keep the two printed looks of the former four-look sample.
                printMedia.append(contentsOf: ["kodak_portra_endura", "kodak_2383"])
            }
            for printStock in printMedia {
                let printID = "\(film.stock)__\(printStock)"
                looks.append(Look(
                    id: printID,
                    film: film.stock,
                    print: printStock,
                    scanFilm: false,
                    isCanonical: catalogueIDs.contains(printID)
                ))
            }

            // Every direct scan in the slice 4 fixture uses this placeholder
            // print profile; the printing stage itself is bypassed.
            let scanPrint = "kodak_portra_endura"
            let scanID = "\(film.stock)__\(scanPrint)__scan"
            looks.append(Look(
                id: scanID,
                film: film.stock,
                print: scanPrint,
                scanFilm: true,
                isCanonical: catalogueIDs.contains(scanID)
            ))
        }

        let printedLooks = looks.filter { !$0.scanFilm }
        let directScans = looks.filter { $0.scanFilm }
        XCTAssertEqual(looks.count, 42)
        XCTAssertEqual(Set(looks.map(\.id)).count, 42)
        XCTAssertEqual(Set(looks.map(\.film)).count, 20)
        XCTAssertEqual(printedLooks.count, 22)
        XCTAssertEqual(Set(printedLooks.map(\.film)).count, 20)
        XCTAssertEqual(Set(printedLooks.map(\.print)).count, 8)
        XCTAssertEqual(directScans.count, 20)
        XCTAssertEqual(Set(directScans.map(\.film)).count, 20)
        XCTAssertEqual(looks.filter { $0.isCanonical }.count, 38)
        for look in looks {
            let shouldBeCanonical = look.scanFilm
                || StockCatalog.film(stock: look.film)?.isNegative == true
            XCTAssertEqual(
                look.isCanonical, shouldBeCanonical,
                "\(look.id): canonical fixture coverage"
            )
        }
        for legacyID in [
            "kodak_portra_400__kodak_portra_endura",
            "kodak_portra_400__kodak_2383",
            "kodak_portra_400__kodak_portra_endura__scan",
            "fujifilm_velvia_100__kodak_portra_endura__scan",
        ] {
            XCTAssertTrue(
                looks.contains { $0.id == legacyID },
                "\(legacyID): the former subset must remain covered"
            )
        }

        for look in looks {
            XCTContext.runActivity(named: look.id) { _ in
                let lookStart = Date()
                do {
                    let params = try catalogueParams(
                        film: look.film, print: look.print, scanFilm: look.scanFilm
                    )
                    let cpu = try FilmPipeline(params: params).process(rgbIn: input)
                    let plan = try FilmRenderPlan.build(params: params)
                    let gpu = try backend.render(input, plan: plan)
                    dumpNonFiniteChemistryTaps(gpu, name: look.id)
                    assertFiniteRGB(cpu.rgbOut.data, label: "CPU \(look.id)")
                    assertFiniteRGB(gpu.rgbOut.data, label: "Metal \(look.id)")
                    let error = deltaE(cpu.rgbOut.data, gpu.rgbOut.data)
                    let milliseconds = Date().timeIntervalSince(lookStart) * 1000
                    progress("METAL-PARITY \(look.id) \(milliseconds) ms; "
                        + "mean dE2000 \(error.mean), max dE2000 \(error.max)")
                    XCTAssertLessThan(
                        error.mean, 0.5, "\(look.id): the mean dE2000 of the GPU"
                    )
                } catch {
                    let milliseconds = Date().timeIntervalSince(lookStart) * 1000
                    progress("METAL-PARITY \(look.id) \(milliseconds) ms; ERROR \(error)")
                    XCTFail("\(look.id): the CPU/GPU comparison threw \(error)")
                }
            }
        }
    }

    /// The parameters of a catalogue coverage case.
    private func catalogueParams(
        film filmStock: String, print printStock: String, scanFilm: Bool
    ) throws -> PipelineParams {
        let film = try XCTUnwrap(try StockCatalog.profile(stock: filmStock))
        let printProfile = try XCTUnwrap(try StockCatalog.profile(stock: printStock))
        var dirCouplers = DirCouplersParams()
        dirCouplers.diffusionSizeUM = 0.0
        var filmRender = FilmRenderParams(dirCouplers: dirCouplers)
        filmRender.halation.active = false
        filmRender.grain.active = false
        return PipelineParams(
            film: film,
            print: printProfile,
            camera: CameraParams(autoExposure: false),
            filmRender: filmRender,
            printRender: PrintRenderParams(glare: GlareParams(active: false)),
            scanner: ScannerParams(unsharpMaskSigma: 0, unsharpMaskAmount: 0),
            io: IOParams(scanFilm: scanFilm)
        )
    }

    // MARK: - The spatial effects

    /// The GPU reproduces the spatial effects of the CPU pipeline.
    ///
    /// The ten cases of the slice 5 exercise the halation, the diffusion
    /// filters, the lens blurs and the unsharp mask: they are the passes of
    /// the GPU pipeline, and the test checks that they do not change the
    /// image more than they change it on the CPU.
    func testTheGPUReproducesTheSpatialEffects() throws {
        let start = Date()
        progress("METAL-PROGRESS testTheGPUReproducesTheSpatialEffects start")
        defer {
            progress(
                "METAL-PROGRESS testTheGPUReproducesTheSpatialEffects end "
                    + "\(Date().timeIntervalSince(start)) s"
            )
        }
        let backend = try makeBackend()
        let fixture = try JSONValue.load(named: "slice5_spatial")
        let cases = try XCTUnwrap(fixture["cases"]?.arrayElements)
        let image = try XCTUnwrap(fixture["test_image"])
        let size = try XCTUnwrap(image["size"]?.doubles)
        let data = try XCTUnwrap(image["data"]?.flatDoubles)
        let input = RGBImage(width: Int(size[0]), height: Int(size[1]), data: data)
        let film = try ProfileLoader.load(stock: "kodak_portra_400")
        let printProfile = try ProfileLoader.load(stock: "kodak_portra_endura")

        for entry in cases {
            let id = try XCTUnwrap(entry["id"]?.string)
            let params = try makePipelineParams(
                fixture: entry, film: film, print: printProfile
            )
            let cpu = try FilmPipeline(params: params).process(rgbIn: input)
            let plan = try FilmRenderPlan.build(params: params)
            let gpu = try backend.render(input, plan: plan)
            let error = deltaE(cpu.rgbOut.data, gpu.rgbOut.data)
            progress("METAL-PARITY slice5 \(id): mean dE2000 \(error.mean), "
                + "max dE2000 \(error.max)")
            XCTAssertLessThan(error.mean, 0.5, "\(id): the mean dE2000 of the GPU")
        }
    }

    // MARK: - The grain

    /// The grain of the GPU draws from the same distribution as the grain of
    /// the CPU.
    ///
    /// The comparison uses the statistical gate of the slice 6: the spread
    /// of the upstream is the scale of the difference, and the critical
    /// value is the Bonferroni corrected Student t quantile of the family of
    /// the slice 6 (`k = 7.8362`, see `docs/PORTING.md` §3.4).
    func testTheGrainOfTheGPUHasTheStatisticsOfTheCPUGrain() throws {
        let start = Date()
        progress("METAL-PROGRESS testTheGrainOfTheGPUHasTheStatisticsOfTheCPUGrain start")
        defer {
            progress(
                "METAL-PROGRESS testTheGrainOfTheGPUHasTheStatisticsOfTheCPUGrain end "
                    + "\(Date().timeIntervalSince(start)) s"
            )
        }
        let backend = try makeBackend()
        let fixture = try JSONValue.load(named: "slice6_stochastic")
        let cases = try XCTUnwrap(fixture["cases"]?.arrayElements)
        let images = try XCTUnwrap(fixture["images"])
        let size = try XCTUnwrap(images["size"]?.doubles)
        let flat = try XCTUnwrap(images["flat"]?.flatDoubles)
        let image = RGBImage(width: Int(size[0]), height: Int(size[1]), data: flat)

        let entry = try XCTUnwrap(cases.first)
        let id = try XCTUnwrap(entry["id"]?.string)
        let film = try ProfileLoader.load(stock: try XCTUnwrap(entry["film"]?.string))
        let printProfile = try ProfileLoader.load(
            stock: try XCTUnwrap(entry["print"]?.string)
        )
        let aggregate = try XCTUnwrap(entry["grain"]?["aggregate"])

        // The seeds of the comparison (six realisations of each
        // implementation).
        let seeds: [UInt64] = [0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6]
        // The critical value of the gate (the Bonferroni corrected Student
        // t quantile of the family of the slice 6).
        let k = 7.8362
        let upstreamSeeds = 12

        var cpuMeans = [[Double]](repeating: [], count: 3)
        var cpuStds = [[Double]](repeating: [], count: 3)
        var gpuMeans = [[Double]](repeating: [], count: 3)
        var gpuStds = [[Double]](repeating: [], count: 3)

        // The plan of the reference (the grain off) does not depend on the
        // seed: it is built once (the plan of a render is the expensive
        // part of the test in a debug build).
        var plainParams = try makePipelineParams(
            fixture: entry, film: film, print: printProfile
        )
        plainParams.stochastic.seed = seeds[0]
        plainParams.filmRender.grain.active = false
        plainParams.printRender.glare.active = false
        let plainPlan = try FilmRenderPlan.build(params: plainParams)

        for seed in seeds {
            var params = try makePipelineParams(
                fixture: entry, film: film, print: printProfile
            )
            params.stochastic.seed = seed
            params.filmRender.grain.active = true
            params.printRender.glare.active = false

            var plain = params
            plain.filmRender.grain.active = false
            let reference = try FilmPipeline(params: plain).process(rgbIn: image)
            let cpu = try FilmPipeline(params: params).process(rgbIn: image)
            let cpuField = zip(cpu.cmyFilm.data, reference.cmyFilm.data).map { $0 - $1 }
            let cpuStatistics = channelStatistics(cpuField)
            for channel in 0..<3 {
                cpuMeans[channel].append(cpuStatistics[channel].mean)
                cpuStds[channel].append(cpuStatistics[channel].std)
            }

            let gpuPlan = try FilmRenderPlan.build(params: params)
            let gpu = try backend.render(image, plan: gpuPlan)
            let gpuReference = try backend.render(image, plan: plainPlan)
            let gpuField = zip(gpu.cmyFilm.data, gpuReference.cmyFilm.data).map { $0 - $1 }
            let gpuStatistics = channelStatistics(gpuField)
            for channel in 0..<3 {
                gpuMeans[channel].append(gpuStatistics[channel].mean)
                gpuStds[channel].append(gpuStatistics[channel].std)
            }
        }

        // The comparison, with the spread of the upstream as the scale.
        var worst = 0.0
        for channel in 0..<3 {
            for (name, values) in [("mean", gpuMeans[channel]), ("std", gpuStds[channel])] {
                // The CPU reference of the statistic: the mean of the means
                // for the mean, the mean of the standard deviations for the
                // standard deviation (the two statistics are never compared
                // to each other).
                let cpuValues = name == "std" ? cpuStds[channel] : cpuMeans[channel]
                let cpuValue = cpuValues.reduce(0, +) / Double(seeds.count)
                let gpuValue = values.reduce(0, +) / Double(seeds.count)
                let upstream = try XCTUnwrap(aggregate["\(name)_\(channel)"])
                let upstreamMean = try XCTUnwrap(upstream["mean"]?.double)
                let upstreamStd = try XCTUnwrap(upstream["std"]?.double)
                let scale = upstreamStd * (1.0 / Double(seeds.count)
                    + 1.0 / Double(upstreamSeeds)).squareRoot()
                let deviation = abs(gpuValue - cpuValue)
                let tolerance = k * scale
                worst = Swift.max(worst, deviation / Swift.max(scale, 1e-300))
                progress("METAL-PARITY slice6 \(id): the grain \(name)_\(channel): "
                    + "the GPU \(gpuValue), the CPU \(cpuValue), the upstream "
                    + "\(upstreamMean) +- \(upstreamStd), the deviation "
                    + "\(deviation), the tolerance \(tolerance)")
                XCTAssertLessThanOrEqual(
                    deviation, tolerance,
                    "\(id): the grain \(name)_\(channel) of the GPU is not the "
                        + "grain of the CPU"
                )
            }
        }
        progress("METAL-PARITY slice6 \(id): the worst z-score of the grain: \(worst)")
    }

    // MARK: - The timing

    /// The GPU is faster than the CPU on a 1024 × 1024 image.
    ///
    /// The test only **prints** the times: the assertion would be a
    /// measurement of the CI machine, not a property of the port.
    ///
    /// The test is **skipped** unless the environment variable
    /// `RUN_TIMING=1` is set: the CPU side of the measurement costs about
    /// a hundred seconds per run in a debug build (the release build is
    /// about twenty times faster), so the measurement runs in its own step
    /// of the CI, in release.
    func testTheTimingOfTheGPUAndOfTheCPU() throws {
        guard ProcessInfo.processInfo.environment["RUN_TIMING"] == "1" else {
            throw XCTSkip(
                "the timing test only runs when RUN_TIMING=1 (the release step of the CI)"
            )
        }
        let start = Date()
        progress("METAL-PROGRESS testTheTimingOfTheGPUAndOfTheCPU start")
        defer {
            progress(
                "METAL-PROGRESS testTheTimingOfTheGPUAndOfTheCPU end "
                    + "\(Date().timeIntervalSince(start)) s"
            )
        }
        let backend = try makeBackend()
        let width = 1024
        let height = 1024
        // A synthetic camera image: a horizontal ramp.
        var data = [Double](repeating: 0, count: width * height * 3)
        for row in 0..<height {
            for column in 0..<width {
                let value = 0.05 + 0.9 * Double(column) / Double(width)
                for channel in 0..<3 {
                    data[(row * width + column) * 3 + channel] = value
                }
            }
        }
        let image = RGBImage(width: width, height: height, data: data)
        let film = try ProfileLoader.load(stock: "kodak_portra_400")
        let printProfile = try ProfileLoader.load(stock: "kodak_portra_endura")
        let params = PipelineParams(
            film: film,
            print: printProfile,
            camera: CameraParams(autoExposure: false),
            filmRender: FilmRenderParams(grain: GrainParams(active: false)),
            printRender: PrintRenderParams(glare: GlareParams(active: false)),
            scanner: ScannerParams(unsharpMaskSigma: 0, unsharpMaskAmount: 0)
        )

        // The warm up.
        _ = try backend.render(image, params: params)

        var gpuTimes: [Double] = []
        var cpuTimes: [Double] = []
        for _ in 0..<3 {
            let start = Date()
            _ = try backend.render(image, params: params)
            gpuTimes.append(Date().timeIntervalSince(start))

            let cpuStart = Date()
            _ = try FilmPipeline(params: params).process(rgbIn: image)
            cpuTimes.append(Date().timeIntervalSince(cpuStart))
        }
        gpuTimes.sort()
        cpuTimes.sort()
        progress("METAL-TIMING 1024x1024: the GPU \(gpuTimes[1]) s, "
            + "the CPU \(cpuTimes[1]) s, the speed up "
            + "\(cpuTimes[1] / Swift.max(gpuTimes[1], 1e-9))x")
    }
}

#endif
