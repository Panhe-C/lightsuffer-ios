//
//  Mallett2019Tests.swift
//  light suffer胶片 — iOS app
//
//  Upstream parity and method-routing tests for Mallett–Yuksel 2019.
//
//  This file is part of a GPLv3 licensed project; see LICENSE at the repo root.
//

import XCTest
@testable import FilmPhysics

final class Mallett2019Tests: XCTestCase {

    // These are the same numerical gates used by the analogous slice-2
    // hanatos2025 fixture comparisons. Raw values allow 1e-6 relative error
    // with a 1e-8 absolute floor (seven-significant-digit fixture rounding).
    // Every downstream pipeline tap has a 5e-6 maximum-absolute gate. The
    // encoded output additionally uses the existing tightened colour gates:
    // mean dE2000 < 0.01 and max dE2000 < 0.05. Measured maxima are printed
    // by the tests and recorded in docs/PORTING.md; no gate is derived by
    // relaxing an existing threshold.
    private let rawRelativeTolerance = 1e-6
    private let rawAbsoluteFloor = 1e-8
    private let pipelineAbsoluteGate = 5e-6
    private let meanDeltaEGate = 0.01
    private let maxDeltaEGate = 0.05

    private func deltaE(_ reference: [Double], _ produced: [Double]) -> (mean: Double, max: Double) {
        let referenceLab = stride(from: 0, to: reference.count, by: 3).map { index in
            Colour.sRGBToLab((0..<3).map { channel in
                min(max(reference[index + channel], 0), 1)
            })
        }
        let producedLab = stride(from: 0, to: produced.count, by: 3).map { index in
            Colour.sRGBToLab((0..<3).map { channel in
                min(max(produced[index + channel], 0), 1)
            })
        }
        var sum = 0.0
        var maximum = 0.0
        for index in 0..<referenceLab.count {
            let difference = Colour.deltaE2000(referenceLab[index], producedLab[index])
            sum += difference
            maximum = max(maximum, difference)
        }
        return (sum / Double(referenceLab.count), maximum)
    }

    /// The packed table is the exact upstream float64 table, not a rounded
    /// or independently invented spectral basis.
    func testPackedBasisMatchesUpstreamExactly() throws {
        let fixture = try JSONValue.load(named: "mallett2019")
        let rows = try XCTUnwrap(fixture["basis_f64_bits"]?.arrayElements)
        let expected = try rows.map { row in
            try XCTUnwrap(row.arrayElements).map { value in
                let text = try XCTUnwrap(value.string)
                XCTAssertTrue(text.hasPrefix("0x"))
                return try XCTUnwrap(UInt64(text.dropFirst(2), radix: 16))
            }
        }
        let produced = try Resources.mallett2019Basis()
        XCTAssertEqual(produced.count, 81)
        XCTAssertTrue(produced.allSatisfy { $0.count == 3 })
        XCTAssertEqual(produced.map { $0.map(\.bitPattern) }, expected)
        XCTAssertEqual(
            try XCTUnwrap(fixture["upstream"]?["basis_sha256"]?.string),
            "62512d58834221f8ef8824051f39ccefe8bfc667d85d68d4a99fa934bf21b818"
        )
    }

    /// Direct rgb_to_raw_mallett2019 parity on neutral, saturated, dark and
    /// out-of-gamut-ish patches for three films and both App input spaces.
    func testRawConversionMatchesUpstreamFixtures() throws {
        let fixture = try JSONValue.load(named: "mallett2019")
        let samples = try XCTUnwrap(fixture["rgb_samples"]?.doubleRows)
        let interleaved = samples.flatMap { $0 }
        let cases = try XCTUnwrap(fixture["raw_cases"]?.arrayElements)
        let basis = try Resources.mallett2019Basis()
        let illuminants = try Resources.illuminants()
        XCTAssertEqual(samples.count, 13)
        XCTAssertEqual(cases.count, 9)

        var maximumAbsolute = 0.0
        var maximumRelative = 0.0
        for record in cases {
            let filmName = try XCTUnwrap(record["film_profile"]?.string)
            let spaceName = try XCTUnwrap(record["input_color_space"]?.string)
            let decoding = try XCTUnwrap(record["apply_cctf_decoding"]?.bool)
            let expected = try XCTUnwrap(record["raw"]?.flatDoubles)
            let film = try ProfileLoader.load(stock: filmName)
            let illuminantName = try XCTUnwrap(record["reference_illuminant"]?.string)
            let illuminant = try XCTUnwrap(illuminants[illuminantName])
            let colourspace = try XCTUnwrap(RGBColourspace.named(spaceName))
            let produced = try SpectralUpsampling.rgbToRawMallett2019(
                rgb: interleaved,
                sensitivity: SpectralUpsampling.linearSensitivity(of: film),
                basis: basis,
                illuminant: illuminant,
                colourspace: colourspace,
                applyCCTFDecoding: decoding
            )
            XCTAssertEqual(produced.count, expected.count)
            for index in 0..<expected.count {
                let difference = abs(produced[index] - expected[index])
                let scale = max(abs(produced[index]), abs(expected[index]))
                let allowed = max(rawRelativeTolerance * scale, rawAbsoluteFloor)
                let label = "\(filmName) / \(spaceName) / decoding=\(decoding) [\(index)]"
                // Do not replace, skip or tolerate a non-finite result.
                XCTAssertTrue(produced[index].isFinite, label)
                XCTAssertTrue(expected[index].isFinite, label)
                XCTAssertLessThanOrEqual(difference, allowed, label)
                maximumAbsolute = max(maximumAbsolute, difference)
                maximumRelative = max(maximumRelative, difference / max(scale, 1e-300))
            }
        }
        print(
            "[mallett2019 raw] max abs error \(maximumAbsolute), "
                + "max relative error \(maximumRelative)"
        )
    }

    /// The complete CPU pipeline, including Mallett-based print balancing,
    /// matches two independently generated upstream looks tap by tap.
    func testFullPipelineMatchesUpstreamFixtures() throws {
        let fixture = try JSONValue.load(named: "mallett2019")
        let cases = try XCTUnwrap(fixture["pipeline_cases"]?.arrayElements)
        XCTAssertEqual(cases.count, 2)

        for record in cases {
            let name = try XCTUnwrap(record["name"]?.string)
            let film = try ProfileLoader.load(
                stock: try XCTUnwrap(record["film_profile"]?.string)
            )
            let paper = try ProfileLoader.load(
                stock: try XCTUnwrap(record["print_profile"]?.string)
            )
            let params = try makePipelineParams(fixture: record, film: film, print: paper)
            XCTAssertEqual(params.settings.rgbToRawMethod, "mallett2019")
            XCTAssertEqual(params.stochastic.grainSampler, .fast)
            let inputRecord = try XCTUnwrap(record["input"])
            let size = try XCTUnwrap(inputRecord["size"]?.doubles)
            let input = RGBImage(
                width: Int(size[1]),
                height: Int(size[0]),
                data: try XCTUnwrap(inputRecord["data"]?.flatDoubles)
            )
            let pipeline = try FilmPipeline(params: params)
            XCTAssertNil(pipeline.tcLUT)
            XCTAssertNotNil(pipeline.mallett2019Upsampling)
            let result = try pipeline.process(rgbIn: input)
            let taps = try XCTUnwrap(record["taps"])

            let errors = [
                "log_e_film": maxAbsoluteDifference(
                    result.logEFilm.data, try XCTUnwrap(taps["log_e_film"]?.flatDoubles)
                ),
                "cmy_film": maxAbsoluteDifference(
                    result.cmyFilm.data, try XCTUnwrap(taps["cmy_film"]?.flatDoubles)
                ),
                "log_e_print": maxAbsoluteDifference(
                    result.logEPrint.data, try XCTUnwrap(taps["log_e_print"]?.flatDoubles)
                ),
                "cmy_print": maxAbsoluteDifference(
                    result.cmyPrint.data, try XCTUnwrap(taps["cmy_print"]?.flatDoubles)
                ),
            ]
            for (tap, error) in errors.sorted(by: { $0.key < $1.key }) {
                XCTAssertLessThan(error, pipelineAbsoluteGate, "\(name): \(tap)")
            }

            let referenceRGB = try XCTUnwrap(taps["rgb_out"]?.flatDoubles)
            let rgbError = maxAbsoluteDifference(result.rgbOut.data, referenceRGB)
            let colourError = deltaE(referenceRGB, result.rgbOut.data)
            XCTAssertLessThan(colourError.mean, meanDeltaEGate, "\(name): mean dE2000")
            XCTAssertLessThan(colourError.max, maxDeltaEGate, "\(name): max dE2000")

            let balance = try XCTUnwrap(record["derived"]?["print_balance"])
            let midgrayError = maxAbsoluteDifference(
                pipeline.inputs.enlarger.densitySpectralMidgray,
                try XCTUnwrap(balance["density_spectral_midgray"]?.doubles)
            )
            let compensated = try XCTUnwrap(pipeline.inputs.enlarger.densitySpectralMidgrayComp)
            let compensatedError = maxAbsoluteDifference(
                compensated,
                try XCTUnwrap(balance["density_spectral_midgray_comp"]?.doubles)
            )
            XCTAssertLessThan(midgrayError, pipelineAbsoluteGate, "\(name): print mid-grey")
            XCTAssertLessThan(
                compensatedError, pipelineAbsoluteGate, "\(name): compensated print mid-grey"
            )
            print(
                "[mallett2019 pipeline] \(name): "
                    + "tap max \(errors.values.max() ?? .nan), rgb max abs \(rgbError), "
                    + "mean dE2000 \(colourError.mean), max dE2000 \(colourError.max), "
                    + "mid-grey max \(max(midgrayError, compensatedError))"
            )
        }
    }

    /// Method selection is explicit. Unknown names still fail loudly, and a
    /// Mallett request cannot be turned into an image-independent plan.
    func testMethodSelectionAndRenderPlanRejection() throws {
        XCTAssertTrue(FilmRenderPlan.supportsRGBToRawMethod("hanatos2025"))
        XCTAssertFalse(FilmRenderPlan.supportsRGBToRawMethod("mallett2019"))
        XCTAssertFalse(FilmRenderPlan.supportsRGBToRawMethod("unknown"))

        let film = try ProfileLoader.load(stock: "kodak_portra_400")
        let paper = try ProfileLoader.load(stock: "kodak_portra_endura")
        var params = PipelineParams(
            film: film,
            print: paper,
            camera: CameraParams(autoExposure: false),
            scanner: ScannerParams(unsharpMaskSigma: 0, unsharpMaskAmount: 0)
        )
        let hanatos = try FilmPipeline(params: params)
        XCTAssertNotNil(hanatos.tcLUT)
        XCTAssertNil(hanatos.mallett2019Upsampling)

        params.settings.rgbToRawMethod = "mallett2019"
        let mallett = try FilmPipeline(params: params)
        XCTAssertNil(mallett.tcLUT)
        XCTAssertNotNil(mallett.mallett2019Upsampling)
        XCTAssertThrowsError(try FilmRenderPlan.build(params: params))
        XCTAssertThrowsError(try FilmRenderPlan(pipeline: mallett))

        params.settings.rgbToRawMethod = "not-a-method"
        XCTAssertThrowsError(try FilmPipeline(params: params))
        XCTAssertThrowsError(try FilmRenderPlan.build(params: params))
    }

    /// A caller can mutate the public parameter snapshot of an existing plan.
    /// Both evaluators must still reject it before executing hanatos2025.
    func testPlanEvaluatorsRejectMutatedMallettPlan() throws {
        let film = try ProfileLoader.load(stock: "kodak_portra_400")
        let paper = try ProfileLoader.load(stock: "kodak_portra_endura")
        let params = PipelineParams(
            film: film,
            print: paper,
            camera: CameraParams(autoExposure: false),
            scanner: ScannerParams(unsharpMaskSigma: 0, unsharpMaskAmount: 0)
        )
        var plan = try FilmRenderPlan.build(params: params)
        plan.params.settings.rgbToRawMethod = "mallett2019"
        let black = RGBImage(width: 1, height: 1, data: [0, 0, 0])
        XCTAssertThrowsError(try FilmPlanEvaluator.evaluate(plan: plan, rgbIn: black))
        XCTAssertThrowsError(try FilmPlanEvaluatorFloat32.evaluate(plan: plan, rgbIn: black))
    }
}
