import Foundation

public struct ESSClockSynchronizedProgram: Equatable, Sendable {
    public var samples: [Float]
    public var sweepRange: Range<Int>
    public var leadingPilotRange: Range<Int>
    public var trailingPilotRange: Range<Int>
    public var pilot: [Float]
    public var sampleRate: Double

    public init(
        samples: [Float],
        sweepRange: Range<Int>,
        leadingPilotRange: Range<Int>,
        trailingPilotRange: Range<Int>,
        pilot: [Float],
        sampleRate: Double
    ) {
        self.samples = samples
        self.sweepRange = sweepRange
        self.leadingPilotRange = leadingPilotRange
        self.trailingPilotRange = trailingPilotRange
        self.pilot = pilot
        self.sampleRate = sampleRate
    }

    /// Keep the exact timing/pilot windows while emitting no target ESS.
    /// The referenced measurement router sends only the pilots to the main.
    public func referencePreflightProgram() throws -> Self {
        guard sweepRange.lowerBound >= 0, !sweepRange.isEmpty,
              sweepRange.upperBound <= samples.count,
              leadingPilotRange.lowerBound >= 0,
              leadingPilotRange.upperBound <= sweepRange.lowerBound,
              trailingPilotRange.lowerBound >= sweepRange.upperBound,
              trailingPilotRange.upperBound <= samples.count else {
            throw NSError(domain: "ESSClockSyncPilot", code: 55,
                userInfo: [NSLocalizedDescriptionKey: L("參考預檢的 pilot／sweep 視窗無效。", "Invalid pilot or sweep windows for reference preflight.")])
        }
        var copy = self
        copy.samples.replaceSubrange(sweepRange, with: repeatElement(Float.zero, count: sweepRange.count))
        return copy
    }
}

public struct ESSPilotClockDriftEstimate: Equatable, Sendable {
    public var estimatedPartsPerMillion: Double
    public var leadingPilotPositionFrames: Double
    public var trailingPilotPositionFrames: Double
    public var leadingAbsoluteCorrelation: Double
    public var trailingAbsoluteCorrelation: Double
    public var referenceSeparationFrames: Int
    public var usedCapturedTemplate: Bool
    public var capturedTemplateSignalToNoiseDB: Double?
    public var reliable: Bool
}

public enum ESSClockSyncPilotBand: String, Equatable, Sendable {
    case fullRange
    case lowFrequency
}

public enum ESSClockSyncPilot {
    public static let maximumReliablePartsPerMillion = 2_500.0

    /// Limits captured-response matching to the same physical timing lobe.
    /// Low-frequency responses are periodic enough that a wider search can
    /// otherwise lock to the adjacent cycle and report a false clock drift.
    public static func capturedTemplateSearchFrameCount(
        referenceSeparationFrames: Int,
        requestedSearchFrames: Int
    ) -> Int {
        guard referenceSeparationFrames > 0, requestedSearchFrames > 0 else { return 0 }
        let reliableDriftFrames = Int(ceil(
            Double(referenceSeparationFrames)
                * maximumReliablePartsPerMillion / 1_000_000
        ))
        return min(requestedSearchFrames, max(2, reliableDriftFrames))
    }

    public static func makeProgram(
        sweep: [Float],
        sampleRate: Double,
        pilotBand: ESSClockSyncPilotBand = .fullRange,
        pilotDurationSeconds: Double? = nil,
        guardDurationSeconds: Double = 0.05,
        pilotLevelDBFS: Double = -24
    ) throws -> ESSClockSynchronizedProgram {
        let resolvedPilotDuration = pilotDurationSeconds
            ?? (pilotBand == .lowFrequency ? 0.20 : 0.08)
        guard sweep.count >= 4_096,
              sampleRate >= 8_000,
              sampleRate <= 384_000,
              (0.04...0.25).contains(resolvedPilotDuration),
              (0.02...0.5).contains(guardDurationSeconds) else {
            throw error(L("Clock-sync pilot configuration 無效。", "Invalid clock-sync pilot configuration."))
        }
        let pilotCount = Int((resolvedPilotDuration * sampleRate).rounded())
        let guardCount = Int((guardDurationSeconds * sampleRate).rounded())
        let pilot = makePilot(
            count: pilotCount,
            sampleRate: sampleRate,
            levelDBFS: pilotLevelDBFS,
            band: pilotBand
        )
        let guardSamples = Array(repeating: Float.zero, count: guardCount)
        let leadingRange = 0..<pilot.count
        let sweepStart = pilot.count + guardCount
        let sweepRange = sweepStart..<(sweepStart + sweep.count)
        let trailingStart = sweepRange.upperBound + guardCount
        let trailingRange = trailingStart..<(trailingStart + pilot.count)
        var samples: [Float] = []
        samples.reserveCapacity(trailingRange.upperBound)
        samples.append(contentsOf: pilot)
        samples.append(contentsOf: guardSamples)
        samples.append(contentsOf: sweep)
        samples.append(contentsOf: guardSamples)
        samples.append(contentsOf: pilot)
        return .init(
            samples: samples,
            sweepRange: sweepRange,
            leadingPilotRange: leadingRange,
            trailingPilotRange: trailingRange,
            pilot: pilot,
            sampleRate: sampleRate
        )
    }

    /// Fixed-reference Timing pilots must be acquired independently of the
    /// target ESS arrival (different speaker, different delay/transfer path).
    /// Bound acquisition to the programmed quiet guard, not the whole capture,
    /// and keep the existing correlation/drift gates after acquisition.
    public static func estimateFixedReference(
        program: ESSClockSynchronizedProgram, capture: [Float], preRollFrames: Int
    ) throws -> ESSPilotClockDriftEstimate {
        let guardFrames = program.sweepRange.lowerBound - program.leadingPilotRange.upperBound
        guard (8_000...384_000).contains(program.sampleRate), preRollFrames >= 0,
              preRollFrames <= capture.count, program.leadingPilotRange.lowerBound == 0,
              program.pilot.count >= 256, guardFrames > 0,
              program.leadingPilotRange.count == program.pilot.count,
              program.trailingPilotRange.count == program.pilot.count,
              program.trailingPilotRange.lowerBound > program.sweepRange.upperBound,
              program.trailingPilotRange.upperBound <= program.samples.count,
              program.samples.count <= capture.count - preRollFrames,
              !capture.isEmpty, capture.allSatisfy(\.isFinite) else {
            throw error(L("固定參考 pilot capture／guard metadata 無效。", "Invalid capture or guard metadata for fixed-reference pilot."))
        }
        let lowerOffset = -Int((0.1 * program.sampleRate).rounded())
        let upperOffset = min(guardFrames, Int((0.5 * program.sampleRate).rounded()))
        let midpoint = (lowerOffset + upperOffset) / 2
        let radius = (upperOffset - lowerOffset) / 2
        guard let leading = locate(pilot: program.pilot, capture: capture,
            expectedStart: Double(preRollFrames + program.leadingPilotRange.lowerBound + midpoint),
            search: radius), leading.absoluteCorrelation >= 0.2 else {
            throw error(L("固定參考 leading pilot 未通過獨立搜尋（quiet guard 內；correlation 需 ≥0.200）。", "Fixed-reference leading pilot failed independent acquisition (within quiet guard; correlation requires ≥0.200)."))
        }
        let latencyMS = (leading.position - Double(preRollFrames + program.leadingPilotRange.lowerBound))
            * 1_000 / program.sampleRate
        // Keep leading/trailing on this acquired reference lobe. The bounded
        // radius still covers the previously admitted original clock drift.
        let separation = program.trailingPilotRange.lowerBound - program.leadingPilotRange.lowerBound
        let driftMS = Double(separation) / program.sampleRate
            * maximumReliablePartsPerMillion / 1_000
        return try estimate(program: program, capture: capture, preRollFrames: preRollFrames,
            approximateArrivalMilliseconds: latencyMS, searchMilliseconds: min(100, max(5, driftMS + 5)))
    }

    public static func estimate(
        program: ESSClockSynchronizedProgram,
        capture: [Float],
        preRollFrames: Int,
        approximateArrivalMilliseconds: Double,
        searchMilliseconds: Double = 30
    ) throws -> ESSPilotClockDriftEstimate {
        guard !capture.isEmpty,
              preRollFrames >= 0,
              approximateArrivalMilliseconds.isFinite,
              (5...100).contains(searchMilliseconds),
              program.pilot.count >= 256 else {
            throw error(L("Clock-sync pilot capture metadata 無效。", "Invalid clock-sync pilot capture metadata."))
        }
        let arrival = approximateArrivalMilliseconds * program.sampleRate / 1_000
        let search = Int((searchMilliseconds * program.sampleRate / 1_000).rounded())
        let expectedLeading = Double(preRollFrames + program.leadingPilotRange.lowerBound) + arrival
        let expectedTrailing = Double(preRollFrames + program.trailingPilotRange.lowerBound) + arrival
        guard let generatedLeading = locate(
            pilot: program.pilot,
            capture: capture,
            expectedStart: expectedLeading,
            search: search
        ), let generatedTrailing = locate(
            pilot: program.pilot,
            capture: capture,
            expectedStart: expectedTrailing,
            search: search
        ) else {
            throw error(L("Clock-sync pilot 在 capture 中無法定位。", "Unable to locate clock-sync pilot in capture."))
        }
        let generatedMinimumCorrelation = min(
            generatedLeading.absoluteCorrelation,
            generatedTrailing.absoluteCorrelation
        )
        let generatedCorrelationPassed = generatedMinimumCorrelation >= 0.20
        let referenceSeparation = program.trailingPilotRange.lowerBound
            - program.leadingPilotRange.lowerBound
        let capturedTemplateSearch = capturedTemplateSearchFrameCount(
            referenceSeparationFrames: referenceSeparation,
            requestedSearchFrames: search
        )
        // The subwoofer transfer function can move the entire low-frequency
        // response to a different correlation lobe. Anchor the captured
        // template and its trailing search to the same lobe found at the
        // leading pilot. Only their relative displacement represents clock
        // drift; the shared acoustic/group delay must cancel out.
        let sharedAcousticOffset = generatedLeading.position - expectedLeading
        // A generated-reference peak in the 0.20...0.60 range can still be a
        // stable but heavily coloured acoustic response. Prefer comparing the
        // two actual recorded responses in that case; retain the generated
        // result only when the captured template cannot prove itself.
        let capturedTemplateCandidate = generatedMinimumCorrelation < 0.60
            ? locateRepeatedCapture(
                capture: capture,
                expectedLeadingStart: generatedLeading.position,
                expectedTrailingStart: expectedTrailing + sharedAcousticOffset,
                templateCount: program.pilot.count,
                search: capturedTemplateSearch
            )
            : nil
        let capturedTemplatePassed = capturedTemplateCandidate.map {
            $0.signalToNoiseDB >= 10 && $0.trailing.absoluteCorrelation >= 0.20
        } ?? false
        let capturedTemplate = capturedTemplatePassed ? capturedTemplateCandidate : nil
        let leadingPosition = capturedTemplate?.leadingPosition ?? generatedLeading.position
        let trailingPosition = capturedTemplate?.trailing.position ?? generatedTrailing.position
        let observedSeparation = trailingPosition - leadingPosition
        let scale = observedSeparation / Double(referenceSeparation)
        let ppm = (scale - 1) * 1_000_000
        let observationSeconds = Double(referenceSeparation) / program.sampleRate
        let reliable = observationSeconds >= 1.5
            && abs(ppm) <= maximumReliablePartsPerMillion
            && (generatedCorrelationPassed || capturedTemplatePassed)
        return .init(
            estimatedPartsPerMillion: ppm,
            leadingPilotPositionFrames: leadingPosition,
            trailingPilotPositionFrames: trailingPosition,
            leadingAbsoluteCorrelation: generatedLeading.absoluteCorrelation,
            trailingAbsoluteCorrelation: capturedTemplate?.trailing.absoluteCorrelation
                ?? generatedTrailing.absoluteCorrelation,
            referenceSeparationFrames: referenceSeparation,
            usedCapturedTemplate: capturedTemplatePassed,
            capturedTemplateSignalToNoiseDB: capturedTemplateCandidate?.signalToNoiseDB,
            reliable: reliable
        )
    }

    private struct LocatedPilot {
        var position: Double
        var absoluteCorrelation: Double
    }

    private struct CapturedTemplateLocation {
        var leadingPosition: Double
        var trailing: LocatedPilot
        var signalToNoiseDB: Double
    }

    /// A subwoofer/room transfer function can make correlation against the
    /// generated low-frequency pilot very small. The first captured response
    /// is then a better template for the repeated trailing response because
    /// both have passed through the same acoustic path.
    private static func locateRepeatedCapture(
        capture: [Float],
        expectedLeadingStart: Double,
        expectedTrailingStart: Double,
        templateCount: Int,
        search: Int
    ) -> CapturedTemplateLocation? {
        let leadingStart = Int(expectedLeadingStart.rounded())
        guard templateCount >= 256,
              leadingStart >= 0,
              leadingStart + templateCount <= capture.count else { return nil }
        let template = Array(capture[leadingStart..<(leadingStart + templateCount)])
        let signalRMS = centeredRMS(template)
        let noiseEnd = leadingStart
        let noiseStart = max(0, noiseEnd - templateCount)
        guard noiseEnd > noiseStart else { return nil }
        let noiseRMS = centeredRMS(Array(capture[noiseStart..<noiseEnd]))
        let signalToNoiseDB = 20 * log10(
            max(1.0e-15, signalRMS) / max(1.0e-15, noiseRMS)
        )
        guard signalRMS > 1.0e-8,
              let trailing = locateCapturedTemplate(
                template,
                capture: capture,
                expectedStart: expectedTrailingStart,
                search: search
              ) else { return nil }
        return .init(
            leadingPosition: Double(leadingStart),
            trailing: trailing,
            signalToNoiseDB: signalToNoiseDB
        )
    }

    private static func locateCapturedTemplate(
        _ template: [Float],
        capture: [Float],
        expectedStart: Double,
        search: Int
    ) -> LocatedPilot? {
        let templateMean = template.reduce(0.0) { $0 + Double($1) }
            / Double(template.count)
        let centeredTemplate = template.map { Double($0) - templateMean }
        let templateEnergy = centeredTemplate.reduce(0.0) { $0 + $1 * $1 }
        guard templateEnergy > 1.0e-20 else { return nil }
        let expected = Int(expectedStart.rounded())
        let starts = (expected - search)...(expected + search)
        let scores = starts.map { start -> Double in
            guard start >= 0, start + template.count <= capture.count else { return .nan }
            var dot = 0.0
            var sum = 0.0
            var sumSquares = 0.0
            for index in template.indices {
                let sample = Double(capture[start + index])
                dot += centeredTemplate[index] * sample
                sum += sample
                sumSquares += sample * sample
            }
            let captureEnergy = max(
                0,
                sumSquares - sum * sum / Double(template.count)
            )
            return dot / sqrt(max(1.0e-30, templateEnergy * captureEnergy))
        }
        // The two captured pilots traverse the same path and must retain the
        // same sign. Selecting by absolute correlation admits a half-cycle
        // inverted peak on narrow-band LFE responses.
        guard let peak = scores.indices.max(by: {
            let lhs = scores[$0].isFinite ? scores[$0] : -.infinity
            let rhs = scores[$1].isFinite ? scores[$1] : -.infinity
            return lhs < rhs
        }), scores[peak].isFinite, scores[peak] > 0 else { return nil }
        var refined = Double(peak)
        if peak > 0, peak + 1 < scores.count {
            let left = scores[peak - 1]
            let middle = scores[peak]
            let right = scores[peak + 1]
            let denominator = left - 2 * middle + right
            if abs(denominator) > 1.0e-15 {
                refined += 0.5 * (left - right) / denominator
            }
        }
        return .init(
            position: Double(expected - search) + refined,
            absoluteCorrelation: abs(scores[peak])
        )
    }

    private static func centeredRMS(_ values: [Float]) -> Double {
        guard !values.isEmpty else { return 0 }
        let mean = values.reduce(0.0) { $0 + Double($1) } / Double(values.count)
        let energy = values.reduce(0.0) {
            let centered = Double($1) - mean
            return $0 + centered * centered
        }
        return sqrt(energy / Double(values.count))
    }

    private static func locate(
        pilot: [Float],
        capture: [Float],
        expectedStart: Double,
        search: Int
    ) -> LocatedPilot? {
        let expected = Int(expectedStart.rounded())
        let starts = (expected - search)...(expected + search)
        let scores = starts.map { start -> Double in
            guard start >= 0, start + pilot.count <= capture.count else { return .nan }
            var dot = 0.0
            var pilotEnergy = 0.0
            var captureEnergy = 0.0
            for index in pilot.indices {
                let lhs = Double(pilot[index])
                let rhs = Double(capture[start + index])
                dot += lhs * rhs
                pilotEnergy += lhs * lhs
                captureEnergy += rhs * rhs
            }
            return dot / sqrt(max(1.0e-30, pilotEnergy * captureEnergy))
        }
        guard let peak = scores.indices.max(by: {
            let lhs = scores[$0].isFinite ? abs(scores[$0]) : -.infinity
            let rhs = scores[$1].isFinite ? abs(scores[$1]) : -.infinity
            return lhs < rhs
        }), scores[peak].isFinite else { return nil }
        var refined = Double(peak)
        if peak > 0, peak + 1 < scores.count {
            let left = abs(scores[peak - 1])
            let middle = abs(scores[peak])
            let right = abs(scores[peak + 1])
            let denominator = left - 2 * middle + right
            if abs(denominator) > 1.0e-15 {
                refined += 0.5 * (left - right) / denominator
            }
        }
        return .init(
            position: Double(expected - search) + refined,
            absoluteCorrelation: abs(scores[peak])
        )
    }

    private static func makePilot(
        count: Int,
        sampleRate: Double,
        levelDBFS: Double,
        band: ESSClockSyncPilotBand
    ) -> [Float] {
        let duration = Double(count) / sampleRate
        let lower = band == .lowFrequency ? 30.0 : min(1_000, sampleRate * 0.08)
        let upper = band == .lowFrequency ? min(110, sampleRate * 0.38)
            : min(16_000, sampleRate * 0.38)
        let logRatio = log(upper / lower)
        let phaseScale = 2 * Double.pi * lower * duration / logRatio
        let amplitude = pow(10, min(-12, max(-48, levelDBFS)) / 20)
        return (0..<count).map { index in
            let time = Double(index) / sampleRate
            let phase = phaseScale * (exp(time * logRatio / duration) - 1)
            let hann = 0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(max(1, count - 1)))
            return Float(amplitude * hann * sin(phase))
        }
    }

    private static func error(_ message: String) -> NSError {
        NSError(
            domain: "AudioMatrixRouter.ESSClockSyncPilot",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}
