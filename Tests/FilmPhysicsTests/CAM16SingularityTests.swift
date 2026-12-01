//
//  CAM16SingularityTests.swift
//  light suffer胶片 — iOS app
//
//  The singular arithmetic of the CAM16 colour appearance model.
//
//  The chemistry fixture `kodak_portra_400/kodak_portra_endura/combined/
//  direct=False/black=True/white=True` failed twice on the Metal CI with
//  `rgbOut[0] = nan`, while the CPU reference and the `Float32`
//  executable specification of the kernels stayed finite.
//
//  The singularity is the **hue**: the CAM16-UCS of a corrected-to-black
//  scan is exactly `(0, -0, -0)`, so the hue of the output gamut
//  compression is `atan2(-0, -0)` — the one pair IEEE 754-2008 leaves
//  undefined.  A GPU whose fast-math mode drops the special case of the
//  internal division computes `0 / 0` there and returns a NaN, which is
//  then multiplied by the zero chroma (`0 · NaN = NaN`) and poisons the
//  whole output of the pixel.
//
//  These tests pin the singularity down (so that it cannot be forgotten)
//  and check that the guarded angle of the `Float32` specification and the
//  guarded angle of the shading language agree with the CPU reference.
//
//  This file is part of a GPLv3 licensed project; see LICENSE at the repo root.
//

import XCTest
@testable import FilmPhysics

final class CAM16SingularityTests: XCTestCase {

    /// The name of the fixture case that fails on the Metal CI.
    private static let failingCase =
        "kodak_portra_400/kodak_portra_endura/combined/direct=False/black=True/white=True"

    /// The guarded angle is the angle of the C99 table.
    ///
    /// The helper must be **indistinguishable** from `atan2` for the
    /// regular angles, and it must return the values of the C99 table for
    /// the singular pair (the CPU reference returns the signed zeros and
    /// the signed multiples of π).
    func testTheGuardedAngleMatchesTheC99Table() throws {
        // The regular angles are untouched.
        let regular: [(Float, Float)] = [
            (1, 1), (-1, 1), (1, -1), (-1, -1), (0, 1), (1, 0), (-1, 0),
            (0.5, -2), (-0.25, 0.125),
        ]
        for (y, x) in regular {
            XCTAssertEqual(
                FilmPlanEvaluatorFloat32.atan2Safe(y, x), atan2(y, x),
                "the guarded angle of (\(y), \(x)) must be atan2(\(y), \(x))"
            )
        }
        // The singular pair: the table of C99.
        let singular: [(Float, Float, Float)] = [
            (0, 0, 0), (-0.0, -0.0, -Float.pi), (-0.0, 0, -0.0), (0, -0.0, Float.pi),
        ]
        for (y, x, expected) in singular {
            let produced = FilmPlanEvaluatorFloat32.atan2Safe(y, x)
            XCTAssertEqual(
                produced, expected,
                "the guarded angle of (\(y), \(x)) must be the value of the C99 table"
            )
            XCTAssertTrue(
                produced.isFinite,
                "the guarded angle of (\(y), \(x)) must be finite"
            )
        }
    }

    /// A NaN hue poisons the whole output of a black pixel.
    ///
    /// The chroma of a corrected-to-black pixel is exactly zero, so the
    /// hue is multiplied by zero: `0 · NaN = NaN`.  This is the mechanism
    /// of the failure of the Metal CI, and it is why the guard cannot be a
    /// "clean up at the end of the pipeline" (the NaN would then be hidden
    /// instead of fixed).
    func testANaNHuePoisonsTheOutputOfABlackPixel() throws {
        let chroma: Float = 0
        let nanHue = Float.nan
        XCTAssertTrue((chroma * cos(nanHue)).isNaN)
        XCTAssertTrue((chroma * sin(nanHue)).isNaN)
        // The guarded hue keeps the product finite.
        let hue = FilmPlanEvaluatorFloat32.atan2Safe(-0.0, -0.0)
        XCTAssertTrue((chroma * cos(hue)).isFinite)
        XCTAssertTrue((chroma * sin(hue)).isFinite)
    }

    /// The corrected-to-black scan of the failing fixture case reaches the
    /// singular hue.
    ///
    /// The CAM16-UCS of the black is exactly `(0, -0, -0)`: the hue of the
    /// output gamut compression is therefore the singular pair, and the
    /// shaders must handle it explicitly.
    func testTheCorrectedToBlackScanReachesTheSingularHue() throws {
        let fixture = try JSONValue.load(named: "chemistry")
        let entry = try XCTUnwrap(try XCTUnwrap(fixture["pipelines"]?.arrayElements)
            .first { $0["name"]?.string == Self.failingCase })
        let film = try ProfileLoader.load(stock: try XCTUnwrap(entry["film_profile"]?.string))
        let paper = try ProfileLoader.load(stock: try XCTUnwrap(entry["print_profile"]?.string))
        let params = try makePipelineParams(fixture: entry, film: film, print: paper)
        let plan = try FilmRenderPlan.build(params: params)
        let gamut = try XCTUnwrap(plan.gamutCompression)
        let white = (gamut.whiteXYZ[0], gamut.whiteXYZ[1], gamut.whiteXYZ[2])

        // The CAM16-UCS of the black: the two opponent coordinates are
        // exactly zero (of the *negative* sign, because the hue of the
        // achromatic axis is π).
        let jab = FilmPlanEvaluatorFloat32.xyzToCAM16UCS((0, 0, 0), white, gamut.la, gamut.yb)
        XCTAssertEqual(jab.0, 0)
        XCTAssertEqual(jab.1, 0)
        XCTAssertEqual(jab.2, 0)
        XCTAssertTrue(jab.1.sign == .minus, "the first opponent coordinate is -0")
        XCTAssertTrue(jab.2.sign == .minus, "the second opponent coordinate is -0")

        // The hue of the gamut compression is the singular pair.
        XCTAssertEqual(jab.1, -0.0)
        XCTAssertEqual(jab.2, -0.0)
        let hue = FilmPlanEvaluatorFloat32.atan2Safe(jab.2, jab.1)
        XCTAssertEqual(hue, -Float.pi)
        XCTAssertTrue(hue.isFinite)

        // The compression of the black is finite (and zero).
        let compressed = FilmPlanEvaluatorFloat32.compressGamut(
            [0, 0, 0], gamut: gamut,
            toXYZ: plan.gamutRGBToXYZ, fromXYZ: plan.gamutXYZToRGB
        )
        for (channel, value) in compressed.enumerated() {
            XCTAssertTrue(value.isFinite, "the compressed black, channel \(channel)")
            XCTAssertEqual(value, 0, "the compressed black, channel \(channel)")
        }
    }

    /// The plan of the failing fixture case is finite on the CPU.
    ///
    /// The five corrected-to-black pixels of the fixture (the pixels 0, 1,
    /// 2, 60 and 123 of the 12 × 12 image) are exactly black: the `Double`
    /// plan evaluator (the reference of the CPU) and the `Float32`
    /// executable specification of the Metal kernels must agree on that,
    /// and none of them may produce a non-finite value.
    func testTheCorrectedToBlackPixelsOfTheFailingCaseAreFinite() throws {
        let fixture = try JSONValue.load(named: "chemistry")
        let record = try XCTUnwrap(fixture["image"])
        let image = RGBImage(
            width: try XCTUnwrap(record["width"]?.int),
            height: try XCTUnwrap(record["height"]?.int),
            data: try XCTUnwrap(record.flatDoubles)
        )
        let entry = try XCTUnwrap(try XCTUnwrap(fixture["pipelines"]?.arrayElements)
            .first { $0["name"]?.string == Self.failingCase })
        let film = try ProfileLoader.load(stock: try XCTUnwrap(entry["film_profile"]?.string))
        let paper = try ProfileLoader.load(stock: try XCTUnwrap(entry["print_profile"]?.string))
        let params = try makePipelineParams(fixture: entry, film: film, print: paper)
        let plan = try FilmRenderPlan.build(params: params)

        let double = try FilmPlanEvaluator.evaluate(plan: plan, rgbIn: image)
        let float32 = try FilmPlanEvaluatorFloat32.evaluate(plan: plan, rgbIn: image)
        for (label, taps) in [("the double plan", double), ("the float32 plan", float32)] {
            for (index, value) in taps.rgbOut.data.enumerated() {
                XCTAssertTrue(
                    value.isFinite,
                    "\(label): the value \(index) of the failing case is not finite"
                )
            }
        }

        // The five corrected-to-black pixels are exactly black.
        let black = (0..<(image.width * image.height)).filter { pixel in
            (0..<3).allSatisfy { float32.rgbOut.data[pixel * 3 + $0] == 0 }
        }
        XCTAssertEqual(black, [0, 1, 2, 60, 123])
        for pixel in black {
            for channel in 0..<3 {
                XCTAssertEqual(double.rgbOut.data[pixel * 3 + channel], 0)
                XCTAssertEqual(float32.rgbOut.data[pixel * 3 + channel], 0)
            }
        }
    }
}
