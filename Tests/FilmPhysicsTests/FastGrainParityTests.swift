//
//  FastGrainParityTests.swift
//  light suffer胶片 — iOS app
//
//  Statistical parity of the default fast grain sampler with the exact one.
//
//  The fast path is exact below its thresholds, uses rounded normal
//  approximations above them, and inherits the upstream inversion underflow.
//  Consequently this file does not use one blanket tolerance.  Exact-regime
//  fields have a strict zero-difference null hypothesis.  Approximation and
//  underflow cases are compared after subtracting the mean/variance difference
//  and the KS distance of independently computed discrete laws.  A deviation
//  is therefore reported, not hidden inside a wider acceptance band.
//
//  This file is part of a GPLv3 licensed project; see LICENSE at the repo root.
//

import XCTest
@testable import FilmPhysics

final class FastGrainParityTests: XCTestCase {

    // MARK: - Statistical conventions

    /// Fixed input seeds.  The exact stream is independently re-seeded with
    /// `streamSalt`; pairing a fast and an exact realisation does not pair
    /// their random variates (the algorithms consume different stream lengths).
    private let seeds: [UInt64] = [0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6]
    private let blurSeeds: [UInt64] = [
        0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0xF6,
        0xA7, 0xB8, 0xC9, 0xDA, 0xEB, 0xFC,
    ]
    private let streamSalt: UInt64 = 0x9E37_79B9_7F4A_7C15
    private let standardErrors = 5.0
    private var alpha: Double { 2 * Numerics.normalCDF(-standardErrors) }
    private let densityLevels = [0.0, 0.05, 0.5, 0.75, 1.0]

    private struct Moments {
        var count: Int
        var mean: Double
        var variance: Double
        var fourthCentral: Double
    }

    private func moments(_ values: [Double]) -> Moments {
        let count = values.count
        guard count > 0 else {
            return Moments(count: 0, mean: .nan, variance: .nan, fourthCentral: .nan)
        }
        let mean = values.reduce(0, +) / Double(count)
        var second = 0.0
        var fourth = 0.0
        for value in values {
            let centred = value - mean
            let square = centred * centred
            second += square
            fourth += square * square
        }
        return Moments(
            count: count,
            mean: mean,
            variance: second / Double(count),
            fourthCentral: fourth / Double(count)
        )
    }

    /// The exact plug-in variance of the population sample variance.  If
    /// `V_n = n^-1 Σ(X-X̄)²`, then
    ///
    ///   Var(V_n) = (n-1)² μ₄/n³ - (n-1)(n-3) σ⁴/n³.
    ///
    /// The five-standard-error gates use this fourth-moment expression, not
    /// a Gaussian assumption about the sampled grain values.
    private func sampleVarianceVariance(_ sample: Moments) -> Double {
        let n = Double(sample.count)
        let a = (n - 1) * (n - 1) / (n * n * n)
        let b = (n - 1) * (n - 3) / (n * n * n)
        let estimate = a * sample.fourthCentral
            - b * sample.variance * sample.variance
        // A small negative value is only plug-in estimator roundoff.  Never
        // turn a NaN into zero: invalid arithmetic must fail the comparison.
        if estimate.isNaN { return .nan }
        return max(estimate, 0)
    }

    private func score(_ deviation: Double, _ tolerance: Double) -> Double {
        if tolerance > 0 { return abs(deviation) / tolerance }
        return deviation == 0 ? 0 : .infinity
    }

    private func assertFinite(_ values: [Double], _ label: String) {
        XCTAssertNil(
            values.firstIndex(where: { !$0.isFinite }),
            "\(label): a non-finite value was produced"
        )
    }

    // MARK: - Two-sample KS and model-centred assertions

    /// The two-sample Kolmogorov–Smirnov statistic, including every value.
    private func ksStatistic(_ fast: [Double], _ exact: [Double]) -> Double {
        guard !fast.isEmpty, !exact.isEmpty else { return .nan }
        let first = fast.sorted()
        let second = exact.sorted()
        var i = 0
        var j = 0
        var distance = 0.0
        while i < first.count || j < second.count {
            let value: Double
            if j >= second.count || (i < first.count && first[i] <= second[j]) {
                value = first[i]
            } else {
                value = second[j]
            }
            while i < first.count && first[i] == value { i += 1 }
            while j < second.count && second[j] == value { j += 1 }
            let cdfFast = Double(i) / Double(first.count)
            let cdfExact = Double(j) / Double(second.count)
            distance = max(distance, abs(cdfFast - cdfExact))
        }
        return distance
    }

    /// A finite-sample two-sample KS tolerance from Massart's DKW bound.
    ///
    /// For each empirical CDF, `P(sup|F̂-F| > ε) ≤ 2 exp(-2nε²)`.
    /// Spending `alpha/2` on each sample gives
    ///
    ///   ε_n = sqrt(log(4/alpha)/(2n)),  ε_m analogously.
    ///
    /// The triangle inequality gives `|D̂_nm-D| ≤ ε_n+ε_m`, also when the
    /// documented model difference `D` is nonzero.  `alpha` is the two-sided
    /// normal probability beyond 5σ (5.733e-7); this is a distribution-free
    /// finite-sample bound, not a fitted tolerance.  Ties need no special
    /// treatment and the bound is conservative for discrete grain values.
    private func ksTolerance(fastCount: Int, exactCount: Int) -> Double {
        let factor = log(4 / alpha) / 2
        return factor.squareRoot() * (
            1 / Double(fastCount).squareRoot() + 1 / Double(exactCount).squareRoot()
        )
    }

    /// Compares two samples after removing only the independently calculated
    /// model difference.  The variance deltas refer to the *population sample
    /// variance*, including its finite-sample `(n-1)/n` expectation.
    private func assertParity(
        _ label: String,
        fast: [Double],
        exact: [Double],
        expectedMeanDelta: Double,
        expectedVarianceDelta: Double,
        expectedKS: Double
    ) {
        assertFinite(fast, "\(label) fast")
        assertFinite(exact, "\(label) exact")
        let f = moments(fast)
        let e = moments(exact)

        let meanDelta = f.mean - e.mean
        let meanResidual = meanDelta - expectedMeanDelta
        let meanTolerance = standardErrors * (
            f.variance / Double(f.count) + e.variance / Double(e.count)
        ).squareRoot()

        let varianceDelta = f.variance - e.variance
        let varianceResidual = varianceDelta - expectedVarianceDelta
        let varianceTolerance = standardErrors * (
            sampleVarianceVariance(f) + sampleVarianceVariance(e)
        ).squareRoot()

        let observedKS = ksStatistic(fast, exact)
        let ksResidual = observedKS - expectedKS
        let ksTolerance = ksTolerance(fastCount: f.count, exactCount: e.count)

        let meanZ = score(meanResidual, meanTolerance)
        let varianceZ = score(varianceResidual, varianceTolerance)
        let meanReport = "mean=\(f.mean)/\(e.mean) Δ=\(meanDelta) "
            + "model=\(expectedMeanDelta) z=\(meanZ)"
        let varianceReport = "variance=\(f.variance)/\(e.variance) Δ=\(varianceDelta) "
            + "model=\(expectedVarianceDelta) z=\(varianceZ)"
        let distributionReport = "KS=\(observedKS) model=\(expectedKS) "
            + "tolerance=\(ksTolerance)"
        print("FAST-GRAIN-PARITY \(label): n=\(f.count)/\(e.count)")
        print("  \(meanReport); \(varianceReport); \(distributionReport)")
        XCTAssertLessThanOrEqual(
            abs(meanResidual), meanTolerance,
            "\(label): fast-minus-exact mean \(meanDelta), documented model "
                + "difference \(expectedMeanDelta), residual \(meanResidual), "
                + "5-SE tolerance \(meanTolerance)"
        )
        XCTAssertLessThanOrEqual(
            abs(varianceResidual), varianceTolerance,
            "\(label): fast-minus-exact variance \(varianceDelta), documented "
                + "model difference \(expectedVarianceDelta), residual "
                + "\(varianceResidual), 5-SE tolerance \(varianceTolerance)"
        )
        XCTAssertLessThanOrEqual(
            abs(ksResidual), ksTolerance,
            "\(label): two-sample KS \(observedKS), documented model distance "
                + "\(expectedKS), DKW tolerance \(ksTolerance)"
        )
    }

    // MARK: - Independent discrete reference laws

    /// Integer-support reference law.  CDF tables are built from direct PMF
    /// recurrences or normal-CDF differences, independently of both samplers.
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
            for k in mode..<upper {
                pmf[k + 1] = pmf[k] * lambda / Double(k + 1)
            }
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
                Numerics.logGamma(Double(n) + 1)
                    - Numerics.logGamma(Double(mode) + 1)
                    - Numerics.logGamma(Double(n - mode) + 1)
                    + Double(mode) * log(p) + Double(n - mode) * log(q)
            )
            if mode > 0 {
                for k in stride(from: mode - 1, through: 0, by: -1) {
                    pmf[k] = pmf[k + 1] * Double(k + 1) * q
                        / (Double(n - k) * p)
                }
            }
            for k in mode..<n {
                pmf[k + 1] = pmf[k] * Double(n - k) * p / (Double(k + 1) * q)
            }
            var cdf = [Double](repeating: 0, count: n + 1)
            cdf[0] = pmf[0]
            if n > 0 {
                for k in 1...n { cdf[k] = cdf[k - 1] + pmf[k] }
            }
            let mean = Double(n) * p
            return DiscreteLaw(mean: mean, variance: Double(n) * p * q, cdfValues: cdf)
        }

        /// The exact law of `min(max(round(mean+sd*Z),0),maximum)`; a nil
        /// maximum is unbounded.  Survival identities give the moments:
        /// `E[X]=Σ P(X>k)` and `E[X²]=Σ(2k+1)P(X>k)`.  The unbounded table
        /// ends at mean+14sd; the omitted normal tail is below 1e-44.
        static func roundedNormal(mean: Double, sd: Double, maximum: Int? = nil) -> DiscreteLaw {
            let upper = maximum ?? max(Int(ceil(mean + 14 * sd + 2)), 1)
            var cdf = [Double](repeating: 0, count: upper + 1)
            var firstMoment = 0.0
            var secondMoment = 0.0
            for k in 0..<upper {
                cdf[k] = Numerics.normalCDF((Double(k) + 0.5 - mean) / sd)
                let survival = 1 - cdf[k]
                firstMoment += survival
                secondMoment += (2 * Double(k) + 1) * survival
            }
            cdf[upper] = 1
            return DiscreteLaw(
                mean: firstMoment,
                variance: secondMoment - firstMoment * firstMoment,
                cdfValues: cdf
            )
        }

        static func point(_ value: Int) -> DiscreteLaw {
            var cdf = [Double](repeating: 0, count: value + 1)
            cdf[value] = 1
            return DiscreteLaw(mean: Double(value), variance: 0, cdfValues: cdf)
        }

        static func mixture(weights: [Double], laws: [DiscreteLaw]) -> DiscreteLaw {
            precondition(weights.count == laws.count)
            let upper = laws.map(\.upper).max() ?? 0
            var cdf = [Double](repeating: 0, count: upper + 1)
            var mean = 0.0
            var second = 0.0
            for (weight, law) in zip(weights, laws) {
                mean += weight * law.mean
                second += weight * (law.variance + law.mean * law.mean)
                for k in 0..<upper {
                    cdf[k] += weight * law.cdf(k)
                }
            }
            cdf[upper] = 1
            return DiscreteLaw(
                mean: mean, variance: second - mean * mean, cdfValues: cdf
            )
        }
    }

    private func theoreticalKS(_ fast: DiscreteLaw, _ exact: DiscreteLaw) -> Double {
        var distance = 0.0
        for k in 0...max(fast.upper, exact.upper) {
            distance = max(distance, abs(fast.cdf(k) - exact.cdf(k)))
        }
        return distance
    }

    private func assertLaws(
        _ label: String,
        fast: [Double],
        exact: [Double],
        fastLaw: DiscreteLaw,
        exactLaw: DiscreteLaw,
        scale: Double = 1
    ) {
        let nf = Double(fast.count)
        let ne = Double(exact.count)
        let meanDelta = scale * (fastLaw.mean - exactLaw.mean)
        // The expectation of the population sample variance is (n-1)/n σ².
        let varianceDelta = scale * scale * (
            (nf - 1) / nf * fastLaw.variance - (ne - 1) / ne * exactLaw.variance
        )
        assertParity(
            label,
            fast: fast,
            exact: exact,
            expectedMeanDelta: meanDelta,
            expectedVarianceDelta: varianceDelta,
            expectedKS: theoreticalKS(fastLaw, exactLaw)
        )
    }

    // MARK: - Raw sampler laws, including the documented approximations

    private enum Draw {
        case poisson(Double)
        case binomial(n: Int, p: Double)
    }

    private func draw(_ kind: Draw, sampler: GrainSampler, count: Int, seed: UInt64) -> [Double] {
        var generator = RandomGenerator(seed: seed)
        var result = [Double]()
        result.reserveCapacity(count)
        for _ in 0..<count {
            let value: Int
            switch (kind, sampler) {
            case let (.poisson(lambda), .fast): value = generator.poisson(lambda)
            case let (.poisson(lambda), .exact): value = generator.poissonExact(lambda)
            case let (.binomial(n, p), .fast): value = generator.binomial(n: n, p: p)
            case let (.binomial(n, p), .exact): value = generator.binomialExact(n: n, p: p)
            }
            result.append(Double(value))
        }
        return result
    }

    /// Every fast branch is checked against its own independently computed
    /// law.  Exact branches have zero model delta and zero model KS distance.
    /// Rounded-normal and underflow cases retain their real, measured deltas.
    func testFastAndExactSamplersMatchTheirDocumentedDiscreteLaws() throws {
        struct Case {
            var id: String
            var draw: Draw
            var fastLaw: DiscreteLaw
            var exactLaw: DiscreteLaw
            var fastCount: Int
            var exactCount: Int
        }
        let pUnderflow = 0.99828
        let cases = [
            Case(
                id: "poisson-near-zero-exact", draw: .poisson(0.2),
                fastLaw: .poisson(0.2), exactLaw: .poisson(0.2),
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
                id: "binomial-direct-exact", draw: .binomial(n: 12, p: 0.2),
                fastLaw: .binomial(n: 12, p: 0.2), exactLaw: .binomial(n: 12, p: 0.2),
                fastCount: 40_000, exactCount: 40_000
            ),
            Case(
                id: "binomial-inversion-exact", draw: .binomial(n: 40, p: 0.3),
                fastLaw: .binomial(n: 40, p: 0.3), exactLaw: .binomial(n: 40, p: 0.3),
                fastCount: 40_000, exactCount: 40_000
            ),
            Case(
                id: "binomial-normal", draw: .binomial(n: 400, p: 0.73),
                fastLaw: .roundedNormal(
                    mean: 400 * 0.73, sd: (400 * 0.73 * 0.27).squareRoot(), maximum: 400
                ),
                exactLaw: .binomial(n: 400, p: 0.73),
                fastCount: 40_000, exactCount: 40_000
            ),
            // Fewer fast draws are needed because this branch is a point mass;
            // limiting them also avoids needlessly walking 3,768 steps 40,000
            // times in a debug test.  No observations are discarded.
            Case(
                id: "binomial-inversion-underflow",
                draw: .binomial(n: 3768, p: pUnderflow),
                fastLaw: .point(3768), exactLaw: .binomial(n: 3768, p: pUnderflow),
                fastCount: 768, exactCount: 20_000
            ),
        ]
        for (index, test) in cases.enumerated() {
            let seed = seeds[index % seeds.count]
            let fast = draw(test.draw, sampler: .fast, count: test.fastCount, seed: seed)
            let exact = draw(
                test.draw, sampler: .exact, count: test.exactCount, seed: seed ^ streamSalt
            )
            assertLaws(
                test.id, fast: fast, exact: exact,
                fastLaw: test.fastLaw, exactLaw: test.exactLaw
            )
        }
    }

    // MARK: - Full grain fields in the exact regime

    private struct GrainGeometry {
        enum ValidationError: Error {
            case nonFiniteCurve
        }

        var normalised: [[Double]]
        var layers: [[[Double]]]
        var maxima: [[Double]]
        var minima: [[Double]]
        var counts: [[Double]]
        var opticalDensity: [[Double]]
        var maxDensity: [Double]

        static func validateLayers(_ layers: [[[Double]]]) throws {
            for sample in layers {
                for layer in sample {
                    guard layer.allSatisfy(\.isFinite) else {
                        throw ValidationError.nonFiniteCurve
                    }
                }
            }
        }

        init(film: Profile, grain: GrainParams, pixelSizeUM: Double) throws {
            try Self.validateLayers(film.data.densityCurvesLayers)
            normalised = DensityCurves.normalized(film.data.densityCurves)
            guard normalised.allSatisfy({ $0.allSatisfy(\.isFinite) }) else {
                throw ValidationError.nonFiniteCurve
            }
            layers = film.data.densityCurvesLayers
            maxima = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3)
            for layer in 0..<3 {
                for channel in 0..<3 {
                    var maximum = -Double.infinity
                    for sample in layers {
                        maximum = max(maximum, sample[layer][channel])
                    }
                    maxima[layer][channel] = maximum
                }
            }
            var curveMaxima = [Double](repeating: 0, count: 3)
            for channel in 0..<3 {
                for sample in normalised {
                    curveMaxima[channel] = max(curveMaxima[channel], sample[channel])
                }
            }
            maxDensity = curveMaxima
            minima = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3)
            counts = minima
            opticalDensity = minima
            for channel in 0..<3 {
                let total = (0..<3).reduce(0) { $0 + maxima[$1][channel] }
                for layer in 0..<3 {
                    let fraction = total != 0 ? maxima[layer][channel] / total : 0
                    minima[layer][channel] = fraction * grain.densityMin[channel]
                    maxima[layer][channel] += minima[layer][channel]
                    let area = grain.particleAreaUM2 * grain.particleScale[channel]
                        * grain.particleScaleLayers[layer]
                    counts[layer][channel] = pixelSizeUM * pixelSizeUM * fraction / area
                    opticalDensity[layer][channel] = maxima[layer][channel]
                        / counts[layer][channel]
                }
            }
        }
    }

    /// A pixel scale that keeps every Poisson mean at or below eight.  With
    /// zero uniformity saturation is one.  Poisson draws above 40 (needed to
    /// reach the normal-binomial branch at p=1/2) are therefore negligible;
    /// all smaller-n branches are direct simulation or non-underflow inversion.
    private func exactRegimePixelSize(film: Profile, grain: GrainParams) throws -> Double {
        try GrainGeometry.validateLayers(film.data.densityCurvesLayers)
        if grain.sublayersActive {
            var coefficient = 0.0
            let layers = film.data.densityCurvesLayers
            for channel in 0..<3 {
                let maxima = (0..<3).map { layer in
                    layers.map { $0[layer][channel] }.max() ?? 0
                }
                let total = maxima.reduce(0, +)
                for layer in 0..<3 {
                    coefficient = max(
                        coefficient,
                        maxima[layer] / total / (grain.particleAreaUM2
                            * grain.particleScale[channel] * grain.particleScaleLayers[layer])
                    )
                }
            }
            return (8 / coefficient).squareRoot()
        }
        let scale = grain.particleScale.max() ?? 1
        let subdivisions = Double(max(grain.nSubLayers, 1))
        return (8 * grain.particleAreaUM2 * scale * subdivisions).squareRoot()
    }

    private func density(_ level: Double, geometry: GrainGeometry) -> [Double] {
        geometry.maxDensity.map { level * $0 }
    }

    /// Strict parity of both full grain models when all fast branches are
    /// exact.  This covers all three channels, all three emulsion sublayers,
    /// and the optional single-layer/nSubLayers model on identical densities.
    func testFullGrainParityIsStrictWhereTheFastAlgorithmsAreExact() throws {
        let film = try cachedProfile(stock: "kodak_portra_400")
        for singleLayer in [false, true] {
            var grain = GrainParams()
            grain.sublayersActive = !singleLayer
            grain.uniformity = [0, 0, 0]
            grain.blur = 0
            grain.blurDyeCloudsUM = 0
            grain.microStructure = [0, 0]
            grain.nSubLayers = singleLayer ? 3 : 1
            let pixelSize = try exactRegimePixelSize(film: film, grain: grain)
            let geometry = try GrainGeometry(film: film, grain: grain, pixelSizeUM: pixelSize)
            let width = 32
            let height = 32
            let runSeeds = Array(seeds.prefix(4))

            for level in densityLevels {
                let triplet = density(level, geometry: geometry)
                let input = (0..<(width * height)).flatMap { _ in triplet }
                var fastSamples = [[Double]](repeating: [], count: 3)
                var exactSamples = [[Double]](repeating: [], count: 3)
                var acfFast = [[Double]]()
                var acfExact = [[Double]]()
                for seed in runSeeds {
                    let fast = Grain.apply(
                        densityCMY: input, width: width, height: height,
                        pixelSizeUM: pixelSize, grain: grain,
                        densityCurves: geometry.normalised,
                        densityCurvesLayers: geometry.layers,
                        positiveFilm: false, seed: seed, sampler: .fast
                    )
                    let exact = Grain.apply(
                        densityCMY: input, width: width, height: height,
                        pixelSizeUM: pixelSize, grain: grain,
                        densityCurves: geometry.normalised,
                        densityCurvesLayers: geometry.layers,
                        positiveFilm: false, seed: seed ^ streamSalt, sampler: .exact
                    )
                    let fastEffect = subtract(fast, input)
                    let exactEffect = subtract(exact, input)
                    for channel in 0..<3 {
                        fastSamples[channel].append(contentsOf: stride(
                            from: channel, to: fastEffect.count, by: 3
                        ).map { fastEffect[$0] })
                        exactSamples[channel].append(contentsOf: stride(
                            from: channel, to: exactEffect.count, by: 3
                        ).map { exactEffect[$0] })
                    }
                    acfFast.append(fieldStatistics(
                        fastEffect, width: width, height: height,
                        lags: [1, 2], quantileLevels: []
                    ).autocorrelation)
                    acfExact.append(fieldStatistics(
                        exactEffect, width: width, height: height,
                        lags: [1, 2], quantileLevels: []
                    ).autocorrelation)
                }
                for channel in 0..<3 {
                    assertParity(
                        "\(singleLayer ? "single" : "sublayers")/level=\(level)/channel=\(channel)",
                        fast: fastSamples[channel], exact: exactSamples[channel],
                        expectedMeanDelta: 0, expectedVarianceDelta: 0, expectedKS: 0
                    )
                }
                assertWhiteNoiseACFParity(
                    "\(singleLayer ? "single" : "sublayers")/level=\(level)",
                    fast: acfFast, exact: acfExact, width: width, height: height
                )
            }
        }
    }

    /// White-noise autocorrelation has Bartlett variance approximately 1/P,
    /// where P is the number of horizontal plus vertical pairs.  The helper
    /// averages independent seeds, so the two-sample 5σ scale is
    /// `sqrt(2/(seeds*P))`.  No allowance is made for a sampler difference:
    /// changing the marginal particle law must not create spatial dependence.
    private func assertWhiteNoiseACFParity(
        _ label: String,
        fast: [[Double]], exact: [[Double]], width: Int, height: Int
    ) {
        XCTAssertEqual(fast.count, exact.count)
        for lag in [1, 2] {
            let f = fast.map { $0[lag - 1] }.reduce(0, +) / Double(fast.count)
            let e = exact.map { $0[lag - 1] }.reduce(0, +) / Double(exact.count)
            let pairsPerField = 3 * (height * (width - lag) + (height - lag) * width)
            let tolerance = standardErrors * (
                2 / Double(fast.count * pairsPerField)
            ).squareRoot()
            let deviation = abs(f - e)
            print(
                "FAST-GRAIN-PARITY \(label)/acf\(lag): fast=\(f) exact=\(e) "
                    + "Δ=\(f - e) 5-SE tolerance=\(tolerance)"
            )
            XCTAssertLessThanOrEqual(
                deviation, tolerance,
                "\(label): lag-\(lag) autocorrelation differs (fast \(f), exact \(e))"
            )
        }
    }

    // MARK: - Stock parameters, every emulsion layer

    private struct LayerInput {
        var density: Double
        var densityMax: Double
        var particles: Double
        var uniformity: Double
        var probability: Double
        var lambda: Double
        var scale: Double
    }

    private func layerInput(
        _ geometry: GrainGeometry, grain: GrainParams,
        triplet: [Double], channel: Int, layer: Int
    ) -> LayerInput {
        let planes = Grain.interpolateLayers(
            channel: channel, densityCMY: triplet, width: 1, height: 1,
            densityCurves: geometry.normalised,
            densityCurvesLayers: geometry.layers, positiveFilm: false
        )
        let density = planes[layer][0] + geometry.minima[layer][channel]
        let densityMax = geometry.maxima[layer][channel]
        let probability = min(max(density / densityMax, 1e-6), 1 - 1e-6)
        let saturation = 1 - probability * grain.uniformity[channel] * (1 - 1e-6)
        let particles = geometry.counts[layer][channel]
        return LayerInput(
            density: density,
            densityMax: densityMax,
            particles: particles,
            uniformity: grain.uniformity[channel],
            probability: probability,
            lambda: particles / saturation,
            scale: geometry.opticalDensity[layer][channel] * saturation
        )
    }

    private enum UnderflowRegime {
        case none
        case partial
        case complete
    }

    /// Classifies the inversion over a twelve-standard-deviation interval of
    /// the Poisson population.  A *partial* regime matters: n varies from
    /// pixel to pixel, so `(1-p)^n` can underflow only for the upper part of
    /// the population.  Such a layer gets its full mixture law below; it is
    /// not incorrectly accepted under the zero-difference null.
    private func underflowRegime(_ input: LayerInput) -> UnderflowRegime {
        let p = input.probability
        let q = 1 - p
        let deviation = 12 * input.lambda.squareRoot()
        let low = max(0, Int(floor(input.lambda - deviation)))
        let high = Int(ceil(input.lambda + deviation))
        if pow(q, Double(high)) > 0 { return .none }
        if low >= 25 && Double(high) * p * q <= 10 && pow(q, Double(low)) == 0 {
            return .complete
        }
        return .partial
    }

    /// The exact developed count is Poisson(lambda*p), by Poisson thinning.
    /// The complete-underflow fast count is N itself.  For a partial regime,
    /// mix the exact direct/inversion, rounded-normal, and point-mass
    /// conditional binomial laws with the probabilities of N.  The normal N
    /// table carries its sub-1e-33 upper tail at the last integer; this is far
    /// below every statistical tolerance and no sample is removed.
    private func fastDevelopedLaw(
        _ input: LayerInput, regime: UnderflowRegime, exact: DiscreteLaw
    ) -> DiscreteLaw {
        let nLaw = input.lambda >= 30
            ? DiscreteLaw.roundedNormal(mean: input.lambda, sd: input.lambda.squareRoot())
            : DiscreteLaw.poisson(input.lambda)
        if regime == .complete { return nLaw }
        if regime == .none { return exact }

        let p = input.probability
        let q = 1 - p
        var weights = [Double]()
        var laws = [DiscreteLaw]()
        for n in 0...nLaw.upper {
            weights.append(n == 0 ? nLaw.cdf(0) : nLaw.cdf(n) - nLaw.cdf(n - 1))
            let variance = Double(n) * p * q
            if n == 0 {
                laws.append(.point(0))
            } else if n < 25 {
                laws.append(.binomial(n: n, p: p))
            } else if variance > 10 {
                laws.append(.roundedNormal(
                    mean: Double(n) * p, sd: variance.squareRoot(), maximum: n
                ))
            } else if pow(q, Double(n)) == 0 {
                laws.append(.point(n))
            } else {
                laws.append(.binomial(n: n, p: p))
            }
        }
        return .mixture(weights: weights, laws: laws)
    }

    /// Stock defaults at a 5 µm pixel pitch exercise the rounded-normal
    /// branches and the real dense-layer underflow.  Every density/channel/
    /// layer gets mean, variance and KS assertions.  Non-underflow cases keep
    /// the strict zero-delta parity null.  Underflow cases use the exact laws
    /// above; the measured mismatch is printed in full and only its residual
    /// from theory is subjected to the 5-SE/DKW gates.
    func testStockDefaultParticleParityForEveryDensityChannelAndLayer() throws {
        let film = try cachedProfile(stock: "kodak_portra_400")
        var grain = GrainParams()
        grain.blur = 0
        grain.blurDyeCloudsUM = 0
        grain.microStructure = [0, 0]
        let pixelSize = 5.0
        let geometry = try GrainGeometry(film: film, grain: grain, pixelSizeUM: pixelSize)
        let width = 32
        let height = 32
        let runSeeds = Array(seeds.prefix(3))

        for level in densityLevels {
            let triplet = density(level, geometry: geometry)
            for layer in 0..<3 {
                let inputs = (0..<3).map {
                    layerInput(geometry, grain: grain, triplet: triplet, channel: $0, layer: layer)
                }
                var fastSamples = [[Double]](repeating: [], count: 3)
                var exactSamples = [[Double]](repeating: [], count: 3)
                var acfFast = [[Double]]()
                var acfExact = [[Double]]()
                for seed in runSeeds {
                    var fastRGB = [Double](repeating: 0, count: width * height * 3)
                    var exactRGB = fastRGB
                    for channel in 0..<3 {
                        let input = inputs[channel]
                        let plane = [Double](repeating: input.density, count: width * height)
                        let fast = Grain.layerParticleModel(
                            density: plane, densityMax: input.densityMax,
                            nParticlesPerPixel: input.particles,
                            uniformity: input.uniformity,
                            seed: StochasticSeed.grainLayer(seed: seed, channel: channel, layer: layer),
                            blurParticle: 0, width: width, height: height, sampler: .fast
                        )
                        let exact = Grain.layerParticleModel(
                            density: plane, densityMax: input.densityMax,
                            nParticlesPerPixel: input.particles,
                            uniformity: input.uniformity,
                            seed: StochasticSeed.grainLayer(
                                seed: seed ^ streamSalt, channel: channel, layer: layer
                            ),
                            blurParticle: 0, width: width, height: height, sampler: .exact
                        )
                        fastSamples[channel].append(contentsOf: fast)
                        exactSamples[channel].append(contentsOf: exact)
                        for pixel in 0..<(width * height) {
                            fastRGB[pixel * 3 + channel] = fast[pixel]
                            exactRGB[pixel * 3 + channel] = exact[pixel]
                        }
                    }
                    acfFast.append(fieldStatistics(
                        fastRGB, width: width, height: height,
                        lags: [1, 2], quantileLevels: []
                    ).autocorrelation)
                    acfExact.append(fieldStatistics(
                        exactRGB, width: width, height: height,
                        lags: [1, 2], quantileLevels: []
                    ).autocorrelation)
                }
                for channel in 0..<3 {
                    let input = inputs[channel]
                    let exactLaw = DiscreteLaw.poisson(input.lambda * input.probability)
                    let regime = underflowRegime(input)
                    let fastLaw = fastDevelopedLaw(input, regime: regime, exact: exactLaw)
                    assertLaws(
                        "stock/level=\(level)/layer=\(layer)/channel=\(channel)"
                            + "/p=\(input.probability)/lambda=\(input.lambda)"
                            + "/underflow=\(regime)",
                        fast: fastSamples[channel], exact: exactSamples[channel],
                        fastLaw: fastLaw, exactLaw: exactLaw, scale: input.scale
                    )
                }
                assertWhiteNoiseACFParity(
                    "stock/level=\(level)/layer=\(layer)",
                    fast: acfFast, exact: acfExact, width: width, height: height
                )
            }
        }
    }

    // MARK: - Spatial parity with the stock blur

    /// The stock dye-cloud and final blurs are shared deterministic operators.
    /// Their lag-1/lag-2 correlation therefore has to agree even where the
    /// marginal particle law differs.  Microstructure is disabled to isolate
    /// that claim from its independent multiplicative clumping field.
    ///
    /// Blurred pixels are dependent, so a white-noise standard error would be
    /// invalid.  Twelve independent whole-field realisations provide paired
    /// fast-exact ACF differences.  Their empirical standard error is gated by
    /// a Student-t quantile with eleven degrees of freedom.  The six ACF tests
    /// form a family with 1% family-wise alpha (Bonferroni per-test alpha
    /// 0.01/6); no absolute or relative tolerance is added.
    func testStockBlurPreservesLagOneAndTwoAutocorrelation() throws {
        let film = try cachedProfile(stock: "kodak_portra_400")
        var grain = GrainParams()
        grain.microStructure = [0, 0]
        let pixelSize = 5.0
        let geometry = try GrainGeometry(film: film, grain: grain, pixelSizeUM: pixelSize)
        let width = 24
        let height = 24
        for level in [0.0, 0.5, 1.0] {
            let triplet = density(level, geometry: geometry)
            let input = (0..<(width * height)).flatMap { _ in triplet }
            var differences = [[Double]](repeating: [], count: 2)
            for seed in blurSeeds {
                let fast = Grain.apply(
                    densityCMY: input, width: width, height: height,
                    pixelSizeUM: pixelSize, grain: grain,
                    densityCurves: geometry.normalised,
                    densityCurvesLayers: geometry.layers,
                    positiveFilm: false, seed: seed, sampler: .fast
                )
                let exact = Grain.apply(
                    densityCMY: input, width: width, height: height,
                    pixelSizeUM: pixelSize, grain: grain,
                    densityCurves: geometry.normalised,
                    densityCurvesLayers: geometry.layers,
                    positiveFilm: false, seed: seed ^ streamSalt, sampler: .exact
                )
                let f = fieldStatistics(
                    fast, width: width, height: height, lags: [1, 2], quantileLevels: []
                ).autocorrelation
                let e = fieldStatistics(
                    exact, width: width, height: height, lags: [1, 2], quantileLevels: []
                ).autocorrelation
                assertFinite(f + e, "stock blur level \(level)")
                for lag in 0..<2 { differences[lag].append(f[lag] - e[lag]) }
            }
            for lag in [1, 2] {
                let values = differences[lag - 1]
                let stats = moments(values)
                let mean = stats.mean
                let standardError = (stats.variance / Double(values.count)).squareRoot()
                let perTestAlpha = StatisticalGate.familyWiseAlpha / 6
                let critical = studentTQuantile(
                    1 - perTestAlpha / 2, degreesOfFreedom: values.count - 1
                )
                let tolerance = critical * standardError
                print(
                    "FAST-GRAIN-PARITY stock-blur/level=\(level)/acf\(lag): "
                        + "mean fast-exact Δ=\(mean), Student-t tolerance=\(tolerance)"
                )
                XCTAssertLessThanOrEqual(
                    abs(mean), tolerance,
                    "stock blur level \(level), lag \(lag): the fast and exact "
                        + "spatial autocorrelations differ"
                )
            }
        }
    }

    /// The selectable exact mode must not change the default algorithm.
    func testDefaultGrainSamplerRemainsFast() {
        XCTAssertEqual(StochasticParams().grainSampler, .fast)
        XCTAssertEqual(StochasticParams.defaultSeed, StochasticParams().seed)
    }
}
