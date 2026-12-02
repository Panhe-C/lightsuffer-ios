//
//  MetalFastGrainParityTests.swift
//  light suffer胶片 — iOS app
//
//  CI-only Metal counterpart of the raw-sampler checks in
//  FastGrainParityTests.swift.  Test-only entry points appended to the real
//  shader source call filmPoisson/filmPoissonExact and
//  filmBinomial/filmBinomialExact; no reimplementation of those functions is
//  compiled for the GPU.  The statistical nulls and bounds are identical to
//  the CPU tests: five standard errors and the finite-sample two-sample DKW
//  bound at alpha = 2 Phi(-5), with independently tabulated discrete laws.
//
//  This file is part of a GPLv3 licensed project; see LICENSE at the repo root.
//

#if canImport(Metal)

import XCTest
import Metal
import Dispatch
@testable import FilmPhysics
@testable import FilmPhysicsMetal

final class MetalFastGrainParityTests: XCTestCase {

    private let standardErrors = 5.0
    private var alpha: Double { 2 * Numerics.normalCDF(-standardErrors) }

    private struct Moments {
        var mean: Double
        var variance: Double
        var fourthCentral: Double
    }

    private func moments(_ values: [Double]) -> Moments {
        let mean = values.reduce(0, +) / Double(values.count)
        var second = 0.0
        var fourth = 0.0
        for value in values {
            let centred = value - mean
            let square = centred * centred
            second += square
            fourth += square * square
        }
        return Moments(
            mean: mean, variance: second / Double(values.count),
            fourthCentral: fourth / Double(values.count)
        )
    }

    private func sampleVarianceVariance(_ sample: Moments, count: Int) -> Double {
        let n = Double(count)
        let estimate = (n - 1) * (n - 1) / (n * n * n) * sample.fourthCentral
            - (n - 1) * (n - 3) / (n * n * n) * sample.variance * sample.variance
        if estimate.isNaN { return .nan }
        return max(estimate, 0)
    }

    private func ksStatistic(_ fast: [Double], _ exact: [Double]) -> Double {
        let first = fast.sorted()
        let second = exact.sorted()
        var i = 0
        var j = 0
        var result = 0.0
        while i < first.count || j < second.count {
            let value: Double
            if j >= second.count || (i < first.count && first[i] <= second[j]) {
                value = first[i]
            } else {
                value = second[j]
            }
            while i < first.count && first[i] == value { i += 1 }
            while j < second.count && second[j] == value { j += 1 }
            result = max(result, abs(
                Double(i) / Double(first.count) - Double(j) / Double(second.count)
            ))
        }
        return result
    }

    /// Integer-support CDF table; the same independent recurrences as the CPU
    /// parity test.  Float32 parameters are converted back to Double before
    /// constructing the law, so the assertion includes GPU parameter rounding.
    private struct DiscreteLaw {
        var mean: Double
        var variance: Double
        var cdfValues: [Double]
        var upper: Int { cdfValues.count - 1 }

        func cdf(_ k: Int) -> Double {
            if k < 0 { return 0 }
            if k >= upper { return 1 }
            return cdfValues[k]
        }

        static func poisson(_ lambda: Double) -> DiscreteLaw {
            let upper = max(Int(ceil(lambda + 14 * lambda.squareRoot() + 16)), 1)
            let mode = Int(floor(lambda))
            var pmf = [Double](repeating: 0, count: upper + 1)
            pmf[mode] = exp(-lambda + Double(mode) * log(lambda)
                - Numerics.logGamma(Double(mode) + 1))
            if mode > 0 {
                for k in stride(from: mode - 1, through: 0, by: -1) {
                    pmf[k] = pmf[k + 1] * Double(k + 1) / lambda
                }
            }
            for k in mode..<upper { pmf[k + 1] = pmf[k] * lambda / Double(k + 1) }
            var cdf = [Double](repeating: 0, count: upper + 1)
            cdf[0] = pmf[0]
            for k in 1...upper { cdf[k] = cdf[k - 1] + pmf[k] }
            return DiscreteLaw(mean: lambda, variance: lambda, cdfValues: cdf)
        }

        static func binomial(n: Int, p: Double) -> DiscreteLaw {
            let q = 1 - p
            let mode = min(max(Int(floor((Double(n) + 1) * p)), 0), n)
            var pmf = [Double](repeating: 0, count: n + 1)
            pmf[mode] = exp(
                Numerics.logGamma(Double(n) + 1) - Numerics.logGamma(Double(mode) + 1)
                    - Numerics.logGamma(Double(n - mode) + 1)
                    + Double(mode) * log(p) + Double(n - mode) * log(q)
            )
            if mode > 0 {
                for k in stride(from: mode - 1, through: 0, by: -1) {
                    pmf[k] = pmf[k + 1] * Double(k + 1) * q / (Double(n - k) * p)
                }
            }
            for k in mode..<n {
                pmf[k + 1] = pmf[k] * Double(n - k) * p / (Double(k + 1) * q)
            }
            var cdf = [Double](repeating: 0, count: n + 1)
            cdf[0] = pmf[0]
            if n > 0 { for k in 1...n { cdf[k] = cdf[k - 1] + pmf[k] } }
            return DiscreteLaw(
                mean: Double(n) * p, variance: Double(n) * p * q, cdfValues: cdf
            )
        }

        static func roundedNormal(mean: Double, sd: Double, maximum: Int? = nil) -> DiscreteLaw {
            let upper = maximum ?? max(Int(ceil(mean + 14 * sd + 2)), 1)
            var cdf = [Double](repeating: 0, count: upper + 1)
            var first = 0.0
            var second = 0.0
            for k in 0..<upper {
                cdf[k] = Numerics.normalCDF((Double(k) + 0.5 - mean) / sd)
                let survival = 1 - cdf[k]
                first += survival
                second += (2 * Double(k) + 1) * survival
            }
            cdf[upper] = 1
            return DiscreteLaw(mean: first, variance: second - first * first, cdfValues: cdf)
        }

        static func point(_ value: Int) -> DiscreteLaw {
            var cdf = [Double](repeating: 0, count: value + 1)
            cdf[value] = 1
            return DiscreteLaw(mean: Double(value), variance: 0, cdfValues: cdf)
        }
    }

    private func theoreticalKS(_ fast: DiscreteLaw, _ exact: DiscreteLaw) -> Double {
        var result = 0.0
        for k in 0...max(fast.upper, exact.upper) {
            result = max(result, abs(fast.cdf(k) - exact.cdf(k)))
        }
        return result
    }

    private func assertParity(
        _ label: String, fast: [Double], exact: [Double],
        fastLaw: DiscreteLaw, exactLaw: DiscreteLaw
    ) {
        // Integer shader outputs cannot hide NaN, but retain the explicit
        // finite assertion used by the floating-point field tests.
        XCTAssertTrue(fast.allSatisfy(\.isFinite), "\(label): non-finite fast output")
        XCTAssertTrue(exact.allSatisfy(\.isFinite), "\(label): non-finite exact output")
        let f = moments(fast)
        let e = moments(exact)
        let nf = Double(fast.count)
        let ne = Double(exact.count)

        let expectedMean = fastLaw.mean - exactLaw.mean
        let meanResidual = f.mean - e.mean - expectedMean
        let meanTolerance = standardErrors * (f.variance / nf + e.variance / ne).squareRoot()
        let expectedVariance = (nf - 1) / nf * fastLaw.variance
            - (ne - 1) / ne * exactLaw.variance
        let varianceResidual = f.variance - e.variance - expectedVariance
        let varianceTolerance = standardErrors * (
            sampleVarianceVariance(f, count: fast.count)
                + sampleVarianceVariance(e, count: exact.count)
        ).squareRoot()

        let observedKS = ksStatistic(fast, exact)
        let expectedKS = theoreticalKS(fastLaw, exactLaw)
        // Each one-sample DKW tail receives alpha/2.  The triangle inequality
        // then bounds |observed KS - theoretical KS| by the sum below.
        let factor = log(4 / alpha) / 2
        let ksTolerance = factor.squareRoot() * (1 / nf.squareRoot() + 1 / ne.squareRoot())

        print("METAL-FAST-GRAIN-PARITY \(label): n=\(fast.count)/\(exact.count)")
        print("  mean fast/exact \(f.mean)/\(e.mean), Δ=\(f.mean - e.mean), "
            + "model=\(expectedMean), residual=\(meanResidual), 5-SE=\(meanTolerance)")
        print("  variance fast/exact \(f.variance)/\(e.variance), "
            + "Δ=\(f.variance - e.variance), model=\(expectedVariance), "
            + "residual=\(varianceResidual), 5-SE=\(varianceTolerance)")
        print("  KS=\(observedKS), model=\(expectedKS), DKW=\(ksTolerance)")
        XCTAssertLessThanOrEqual(abs(meanResidual), meanTolerance, "\(label): mean")
        XCTAssertLessThanOrEqual(
            abs(varianceResidual), varianceTolerance, "\(label): variance"
        )
        XCTAssertLessThanOrEqual(
            abs(observedKS - expectedKS), ksTolerance, "\(label): distribution"
        )
    }

    // MARK: - Test-only entry points into the real shader functions

    private enum Draw {
        case poisson(Float)
        case binomial(n: Int, p: Float)
    }

    private final class SamplerRunner {
        enum RunnerError: Error {
            case commandTimedOut
        }

        let device: MTLDevice
        let queue: MTLCommandQueue
        let library: MTLLibrary
        var pipelines: [String: MTLComputePipelineState] = [:]

        init(backend: MetalBackend) throws {
            device = backend.device
            queue = backend.commandQueue
            let url = try XCTUnwrap(MetalBackend.shaderURL())
            let production = try String(contentsOf: url, encoding: .utf8)
            let entryPoints = """


            kernel void filmTestFastExactPoisson(
                device int *fastOut [[buffer(0)]],
                device int *exactOut [[buffer(1)]],
                constant float &rate [[buffer(2)]],
                constant uint &seed [[buffer(3)]],
                constant uint &fastCount [[buffer(4)]],
                constant uint &exactCount [[buffer(5)]],
                uint gid [[thread_position_in_grid]]
            ) {
                if (gid >= max(fastCount, exactCount)) { return; }
                const uint layer = gid % 3u;
                const uint channel = (gid / 3u) % 3u;
                if (gid < fastCount) {
                    fastOut[gid] = filmPoisson(rate, seed, gid, layer, channel);
                }
                if (gid < exactCount) {
                    exactOut[gid] = filmPoissonExact(
                        rate, seed ^ 0x7F4A7C15u, gid, layer, channel
                    );
                }
            }

            kernel void filmTestFastExactBinomial(
                device int *fastOut [[buffer(0)]],
                device int *exactOut [[buffer(1)]],
                constant int &n [[buffer(2)]],
                constant float &p [[buffer(3)]],
                constant uint &seed [[buffer(4)]],
                constant uint &fastCount [[buffer(5)]],
                constant uint &exactCount [[buffer(6)]],
                uint gid [[thread_position_in_grid]]
            ) {
                if (gid >= max(fastCount, exactCount)) { return; }
                const uint layer = gid % 3u;
                const uint channel = (gid / 3u) % 3u;
                if (gid < fastCount) {
                    fastOut[gid] = filmBinomial(n, p, seed, gid, layer, channel);
                }
                if (gid < exactCount) {
                    exactOut[gid] = filmBinomialExact(
                        n, p, seed ^ 0x7F4A7C15u, gid, layer, channel
                    );
                }
            }
            """
            let options = MTLCompileOptions()
            options.fastMathEnabled = false
            library = try device.makeLibrary(source: production + entryPoints, options: options)
        }

        private func pipeline(named name: String) throws -> MTLComputePipelineState {
            if let cached = pipelines[name] { return cached }
            let function = try XCTUnwrap(library.makeFunction(name: name))
            let pipeline = try device.makeComputePipelineState(function: function)
            pipelines[name] = pipeline
            return pipeline
        }

        func draw(
            _ draw: Draw, fastCount: Int, exactCount: Int, seed: UInt32
        ) throws -> (fast: [Double], exact: [Double]) {
            let name: String
            switch draw {
            case .poisson: name = "filmTestFastExactPoisson"
            case .binomial: name = "filmTestFastExactBinomial"
            }
            let pipeline = try pipeline(named: name)
            let fastBuffer = try XCTUnwrap(device.makeBuffer(
                length: fastCount * MemoryLayout<Int32>.stride, options: .storageModeShared
            ))
            let exactBuffer = try XCTUnwrap(device.makeBuffer(
                length: exactCount * MemoryLayout<Int32>.stride, options: .storageModeShared
            ))
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(fastBuffer, offset: 0, index: 0)
            encoder.setBuffer(exactBuffer, offset: 0, index: 1)
            var fastCounter = UInt32(fastCount)
            var exactCounter = UInt32(exactCount)
            var seed = seed
            switch draw {
            case let .poisson(lambda):
                var rate = lambda
                encoder.setBytes(&rate, length: MemoryLayout<Float>.stride, index: 2)
                encoder.setBytes(&seed, length: MemoryLayout<UInt32>.stride, index: 3)
                encoder.setBytes(&fastCounter, length: MemoryLayout<UInt32>.stride, index: 4)
                encoder.setBytes(&exactCounter, length: MemoryLayout<UInt32>.stride, index: 5)
            case let .binomial(n, probability):
                var trials = Int32(n)
                var p = probability
                encoder.setBytes(&trials, length: MemoryLayout<Int32>.stride, index: 2)
                encoder.setBytes(&p, length: MemoryLayout<Float>.stride, index: 3)
                encoder.setBytes(&seed, length: MemoryLayout<UInt32>.stride, index: 4)
                encoder.setBytes(&fastCounter, length: MemoryLayout<UInt32>.stride, index: 5)
                encoder.setBytes(&exactCounter, length: MemoryLayout<UInt32>.stride, index: 6)
            }
            let groupWidth = min(pipeline.maxTotalThreadsPerThreadgroup, 64)
            encoder.dispatchThreads(
                MTLSize(width: max(fastCount, exactCount), height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: groupWidth, height: 1, depth: 1)
            )
            encoder.endEncoding()
            let completed = DispatchSemaphore(value: 0)
            command.addCompletedHandler { _ in completed.signal() }
            command.commit()
            guard completed.wait(timeout: .now() + 15) != .timedOut else {
                throw RunnerError.commandTimedOut
            }
            if let error = command.error { throw error }
            XCTAssertEqual(command.status, .completed)

            let fastPointer = fastBuffer.contents().bindMemory(
                to: Int32.self, capacity: fastCount
            )
            let exactPointer = exactBuffer.contents().bindMemory(
                to: Int32.self, capacity: exactCount
            )
            return (
                (0..<fastCount).map { Double(fastPointer[$0]) },
                (0..<exactCount).map { Double(exactPointer[$0]) }
            )
        }
    }

    /// The actual Metal fast and exact samplers obey the same strict exact
    /// branches and the same model-centred approximation/underflow bounds as
    /// the CPU.  Counters cover every layer and channel index.  Sample counts
    /// are identical to the CPU raw-sampler cases (40,000 per side, except
    /// 768 fast and 20,000 exact underflow draws).  Every GPU command has a
    /// bounded wait and the complete suite has a hard one-minute budget.
    func testMetalFastAndExactSamplersMatchTheirDocumentedDiscreteLaws() throws {
        struct Case {
            var id: String
            var draw: Draw
            var fastLaw: DiscreteLaw
            var exactLaw: DiscreteLaw
            var fastCount: Int
            var exactCount: Int
        }
        let start = Date()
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
        let runner = try SamplerRunner(backend: backend)
        let pUnderflow = Float(0.99828)
        let pNormal = Float(0.73)
        let smallPoisson = Float(0.2)
        let pDirect = Float(0.2)
        let pInversion = Float(0.3)
        let cases = [
            Case(
                id: "poisson-near-zero-exact", draw: .poisson(smallPoisson),
                fastLaw: .poisson(Double(smallPoisson)),
                exactLaw: .poisson(Double(smallPoisson)),
                fastCount: 40_000, exactCount: 40_000
            ),
            Case(
                id: "poisson-normal-30", draw: .poisson(30),
                fastLaw: .roundedNormal(mean: 30, sd: 30.0.squareRoot()),
                exactLaw: .poisson(30), fastCount: 40_000, exactCount: 40_000
            ),
            Case(
                id: "poisson-normal-137", draw: .poisson(137),
                fastLaw: .roundedNormal(mean: 137, sd: 137.0.squareRoot()),
                exactLaw: .poisson(137), fastCount: 40_000, exactCount: 40_000
            ),
            Case(
                id: "binomial-direct-exact", draw: .binomial(n: 12, p: pDirect),
                fastLaw: .binomial(n: 12, p: Double(pDirect)),
                exactLaw: .binomial(n: 12, p: Double(pDirect)),
                fastCount: 40_000, exactCount: 40_000
            ),
            Case(
                id: "binomial-inversion-exact", draw: .binomial(n: 40, p: pInversion),
                fastLaw: .binomial(n: 40, p: Double(pInversion)),
                exactLaw: .binomial(n: 40, p: Double(pInversion)),
                fastCount: 40_000, exactCount: 40_000
            ),
            Case(
                id: "binomial-normal", draw: .binomial(n: 400, p: pNormal),
                fastLaw: .roundedNormal(
                    mean: Double(400 * pNormal),
                    sd: Double(400 * pNormal * (1 - pNormal)).squareRoot(), maximum: 400
                ),
                exactLaw: .binomial(n: 400, p: Double(pNormal)),
                fastCount: 40_000, exactCount: 40_000
            ),
            Case(
                id: "binomial-inversion-underflow",
                draw: .binomial(n: 3768, p: pUnderflow),
                fastLaw: .point(3768),
                exactLaw: .binomial(n: 3768, p: Double(pUnderflow)),
                fastCount: 768, exactCount: 20_000
            ),
        ]
        for (index, test) in cases.enumerated() {
            let output = try runner.draw(
                test.draw, fastCount: test.fastCount, exactCount: test.exactCount,
                seed: UInt32(0xA1 + index)
            )
            assertParity(
                test.id, fast: output.fast, exact: output.exact,
                fastLaw: test.fastLaw, exactLaw: test.exactLaw
            )
        }
        let elapsed = Date().timeIntervalSince(start)
        print("METAL-FAST-GRAIN-PARITY elapsed=\(elapsed) s")
        XCTAssertLessThan(elapsed, 60, "the Metal fast-grain parity suite exceeded one minute")
    }
}

#endif
