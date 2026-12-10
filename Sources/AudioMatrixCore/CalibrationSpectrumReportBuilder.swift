import Accelerate
import Foundation

/// Pure offline builder that reads the active Calibration workspace snapshot,
/// staged FIR deployment, Bass Management settings, and raw `.amrraw`/`.amfir`
/// assets to generate the complete JSON payload for the interactive standalone
/// HTML spectrum explorer (`CalibrationSpectrumExplorer.html`).
///
/// Strictly read-only: never mutates audio, DSP, settings, or saved assets.
/// Distinguishes real measured captures, `.amfir` filter responses, offline
/// predictions, and unverified diagnostic takes without fabricating PASS.
public enum CalibrationSpectrumReportBuilder {
    public struct Snapshot: Sendable {
        public var workspace: CalibrationWorkspace
        public var activeProfile: CalibrationProfile
        public var stagedBank: FIRPlaybackDeployment?
        public var bassSettings: BassManagementPlaybackSettings
        public var assetsDirectoryURL: URL
        public var microphoneCurve: MicrophoneCalibrationCurve?
        public var generatedAt: Date
        public var language: AppLanguage

        public init(
            workspace: CalibrationWorkspace,
            activeProfile: CalibrationProfile,
            stagedBank: FIRPlaybackDeployment?,
            bassSettings: BassManagementPlaybackSettings,
            assetsDirectoryURL: URL,
            microphoneCurve: MicrophoneCalibrationCurve?,
            generatedAt: Date = Date(),
            language: AppLanguage = AppLocalization.current
        ) {
            self.workspace = workspace
            self.activeProfile = activeProfile
            self.stagedBank = stagedBank
            self.bassSettings = bassSettings
            self.assetsDirectoryURL = assetsDirectoryURL
            self.microphoneCurve = microphoneCurve
            self.generatedAt = generatedAt
            self.language = language
        }
    }

    private struct BiText: Sendable {
        var zh: String
        var en: String
        func value(for language: AppLanguage) -> String {
            L(zh, en, language: language)
        }
    }

    public struct Payload: Encodable, Sendable {
        public var meta: MetaPayload
        public var lfe: LFEPayload?
        public var bank: BankPayload
        public var zoom: ZoomPayload
        public var inband: InBandPayload?
        public var xover: XoverPayload?
    }

    public struct MetaPayload: Encodable, Sendable {
        public var lang: String
        public var profileName: String
        public var generatedAt: String
        public var bankID: String
        public var bankIDZh: String
        public var bankIDEn: String
        public var tapCount: Int
        public var sampleRate: Double
        public var bankPreTrimDB: Double?
        public var subSummary: String
        public var subSummaryZh: String
        public var subSummaryEn: String
        public var kpis: [KPIItem]
    }

    public struct KPIItem: Encodable, Sendable {
        public var title: String
        public var titleZh: String
        public var titleEn: String
        public var value: String
        public var valueZh: String
        public var valueEn: String
        public var tone: String // "success" | "warning" | "muted"
    }

    public struct LFEPayload: Encodable, Sendable {
        public var channelLabel: String
        public var f: [Double]
        public var oldB: [Double]?
        public var oldBLabel: String?
        public var oldBLabelZh: String?
        public var oldBLabelEn: String?
        public var newB: [Double]?
        public var newBLabel: String?
        public var newBLabelZh: String?
        public var newBLabelEn: String?
        public var after: [Double]?
        public var afterLabel: String?
        public var afterLabelZh: String?
        public var afterLabelEn: String?
        public var oldF: [Double]?
        public var oldFLabel: String?
        public var oldFLabelZh: String?
        public var oldFLabelEn: String?
        public var newF: [Double]?
        public var newFLabel: String?
        public var newFLabelZh: String?
        public var newFLabelEn: String?
        public var summaryNote: String
        public var summaryNoteZh: String
        public var summaryNoteEn: String
    }

    public struct BankPayload: Encodable, Sendable {
        public var f: [Double]
        public var ch: [BankChannel]
    }

    public struct BankChannel: Encodable, Sendable {
        public var s: String
        public var o: String
        public var id: String
        public var nt: Double
        public var isLF: Bool
        public var fir: [Double]?
        public var pre: [Double]?
        public var post: [Double]?
        public var after: [Double]?
        public var afterLabel: String?
        public var afterLabelZh: String?
        public var afterLabelEn: String?
        public var afterPassed: Bool?
    }

    public struct ZoomPayload: Encodable, Sendable {
        public var f: [Double]
        public var ch: [ZoomChannel]
        public var trims: [TrimComparison]
        public var pink: [PinkLevelRow]
    }

    public struct ZoomChannel: Encodable, Sendable {
        public var s: String
        public var o: String
        public var r: [Double]
    }

    public struct TrimComparison: Encodable, Sendable {
        public var s: String
        public var o: String
        public var cur: Double
        public var ess: Double?
    }

    public struct PinkLevelRow: Encodable, Sendable {
        public var short: String
        public var out: String
        public var pinkDBFS: Double
        public var pinkRel: Double
        public var essRel: Double?
        public var savedTrim: Double
    }

    public struct InBandPayload: Encodable, Sendable {
        public var appliedDB: Double
        public var trialDB: Double
        public var fitBands: [Double]
        public var bands: [InBandRow]
    }

    public struct InBandRow: Encodable, Sendable {
        public var hz: Double
        public var cDB: Double
        public var lfeDB: Double
        public var delta: Double
        public var snrC: Double
        public var snrL: Double
        public var spread: Double
        public var isFit: Bool
    }

    public struct XoverPayload: Encodable, Sendable {
        public var curD: Double
        public var curP: Bool
        public var f: [Double]
        public var channels: [XoverChannel]
    }

    public struct XoverChannel: Encodable, Sendable {
        public var key: String
        public var short: String
        public var out: String
        public var fc: Double
        public var src: String
        public var srcZh: String
        public var srcEn: String
        public var m: [Double]
        public var mp: [Double]
        public var s: [Double]
        public var sp: [Double]
        public var u: [Double]
        public var up: [Double]
        public var ou: [Double]?
        public var oldLabel: String?
        public var oldLabelZh: String?
        public var oldLabelEn: String?
    }

    public static func buildPayload(from snapshot: Snapshot) -> Payload {
        let profile = snapshot.activeProfile
        let workspace = snapshot.workspace
        let assetByID = Dictionary(uniqueKeysWithValues: profile.assets.map { ($0.id, $0) })
        let filterByID = Dictionary(uniqueKeysWithValues: workspace.firFilters.map { ($0.id, $0) })
        let stagedLanes = snapshot.stagedBank?.lanes ?? []
        let activeChannels = profile.channels.filter { $0.isIncluded && ($0.role ?? .unassigned) != .unassigned }
            .sorted { $0.endpoint.channel < $1.endpoint.channel }
        let bankPreTrimDB: Double? = snapshot.stagedBank.map { 20 * log10(max(1e-6, Double($0.headroomGain))) }

        // Deconvolution & DFT caches so each raw ESS is FFT'd at most once and DFT setups are reused.
        var dftCache: [Int: vDSP.DiscreteFourierTransform<Float>] = [:]
        func forwardDFT(count nfft: Int) -> vDSP.DiscreteFourierTransform<Float>? {
            if let existing = dftCache[nfft] { return existing }
            guard let created = try? vDSP.DiscreteFourierTransform<Float>(
                previous: nil, count: nfft, direction: .forward,
                transformType: .complexComplex, ofType: Float.self
            ) else { return nil }
            dftCache[nfft] = created
            return created
        }

        var sessionSpecCache: [MeasurementSessionID: ComplexSpectrum] = [:]
        func spectrum(for session: MeasurementProvenance) -> ComplexSpectrum? {
            if let cached = sessionSpecCache[session.id] { return cached }
            guard let spec = deconvolveSession(
                session,
                assetByID: assetByID,
                root: snapshot.assetsDirectoryURL,
                mic: snapshot.microphoneCurve,
                dftLookup: forwardDFT
            ) else { return nil }
            sessionSpecCache[session.id] = spec
            return spec
        }

        // FIR FFT cache keyed by filterID.
        var firSpecCache: [FIRFilterID: FIRMagnitudeSpectrum] = [:]
        func firSpectrum(for filterID: FIRFilterID, coeffsOverride: [Float]? = nil, rateOverride: Double? = nil) -> FIRMagnitudeSpectrum? {
            if let cached = firSpecCache[filterID] { return cached }
            let coeffs: [Float]
            let rate: Double
            if let override = coeffsOverride, let r = rateOverride, !override.isEmpty {
                coeffs = override
                rate = r
            } else if let filter = filterByID[filterID],
                      let asset = assetByID[filter.coefficientAssetID],
                      let loaded = try? FIRCoefficientAssetCodec.load(
                          from: snapshot.assetsDirectoryURL.appendingPathComponent(asset.storedFilename),
                          expectedChecksum: filter.coefficientChecksum
                      ) {
                coeffs = loaded.coefficients
                rate = loaded.sampleRate
            } else {
                return nil
            }
            guard let spec = computeFIRSpectrum(coefficients: coeffs, sampleRate: rate, dftLookup: forwardDFT) else { return nil }
            firSpecCache[filterID] = spec
            return spec
        }

        // Gather latest workbench groups for this profile (newest first).
        let profileGroups = workspace.measurementWorkbenchGroups
            .filter { $0.profileID == profile.id }
            .sorted { $0.createdAt > $1.createdAt }

        // 1. Build Bank (Tab 3) & Broadband ESS Trim Inputs (for Tab 4)
        let bankFreqs = logGrid(from: 25.0, to: 18_000.0, count: 61)
        let zoomFreqs = logGrid(from: 200.0, to: 4_000.0, count: 41)
        var bankChannels: [BankChannel] = []
        var preferredZoomChannels: [ZoomChannel] = []
        var fallbackZoomChannels: [ZoomChannel] = []
        var essInputs: [BandLimitedLevelCalibration.BroadbandESSInput] = []
        var afterPassCount = 0
        var afterMeasuredCount = 0

        for channel in activeChannels {
            guard let role = channel.role else { continue }
            let shortName = role.shortLabel
            let outLabel = "Out \(channel.endpoint.channel)"
            let speakerID = channel.physicalSpeakerID

            // Active staged FIR lane for this channel (or fallback to latest filter for speaker)
            let stagedLane = stagedLanes.first { laneDep in
                guard laneDep.lane.mode == .correction else { return false }
                return matches(laneDep.lane.endpointBinding, channel.endpoint)
                    || (speakerID != nil && laneDep.lane.speakerID == speakerID)
            }
            let activeFilterID = stagedLane?.lane.filterID
                ?? workspace.firFilters
                    .filter { matches($0.endpointBinding, channel.endpoint) && $0.trialRunID == nil }
                    .max(by: { $0.createdAt < $1.createdAt })?.id

            let firSpec = activeFilterID.flatMap { fid in
                firSpectrum(
                    for: fid,
                    coeffsOverride: stagedLane?.coefficients,
                    rateOverride: snapshot.stagedBank?.sampleRate
                )
            }
            let firCurve = firSpec.map { sampleMagnitude($0, at: bankFreqs, octaveFraction: 12) }

            // Best wideband Before session for full-range channels
            var preCurve: [Double]? = nil
            var postCurve: [Double]? = nil
            var afterCurve: [Double]? = nil
            var afterLabel: BiText? = nil
            var afterPassed: Bool? = nil

            if !role.isLowFrequency {
                let beforeSession = selectBeforeSession(
                    for: channel,
                    activeFilterID: activeFilterID,
                    filterByID: filterByID,
                    sessions: workspace.measurementSessions,
                    widebandOnly: true
                )
                if let before = beforeSession, let spec = spectrum(for: before) {
                    let rawPre = sampleTransferDB(spec, at: bankFreqs, octaveFraction: 12)
                    preCurve = rawPre
                    if let firDB = firCurve {
                        postCurve = zip(rawPre, firDB).map { round2($0 + $1 + channel.levelTrimDB) }
                    } else {
                        postCurve = rawPre.map { round2($0 + channel.levelTrimDB) }
                    }
                    // Add to zoom curves (prefer front L/R/C + rear heights, then pad up to 6)
                    let zoomPreferred: Set<CalibrationChannelRole> = [.frontLeft, .frontRight, .center, .topRearLeft, .topRearRight]
                    let zCurve = sampleTransferDB(spec, at: zoomFreqs, octaveFraction: 24)
                    if zoomPreferred.contains(role) {
                        preferredZoomChannels.append(ZoomChannel(s: shortName, o: outLabel, r: zCurve))
                    } else if fallbackZoomChannels.count < 6 {
                        fallbackZoomChannels.append(ZoomChannel(s: shortName, o: outLabel, r: zCurve))
                    }
                    // Add to ESS broadband trim estimator
                    if let input = buildBroadbandInput(
                        channel: channel,
                        role: role,
                        session: before,
                        stagedLane: stagedLane,
                        assetByID: assetByID,
                        root: snapshot.assetsDirectoryURL
                    ) {
                        essInputs.append(input)
                    }
                }

                // Latest real measured FIR After (session OR raw capture from workbench firAfter attempt)
                if let afterInfo = extractLatestFIRAfterCurve(
                    for: channel,
                    activeFilterID: activeFilterID,
                    beforeSession: beforeSession,
                    sessions: workspace.measurementSessions,
                    groups: profileGroups,
                    assetByID: assetByID,
                    root: snapshot.assetsDirectoryURL,
                    mic: snapshot.microphoneCurve,
                    freqs: bankFreqs,
                    bankPreTrimDB: bankPreTrimDB ?? 0,
                    spectrumLookup: spectrum,
                    dftLookup: forwardDFT
                ) {
                    afterCurve = afterInfo.curve
                    afterLabel = afterInfo.label
                    afterPassed = afterInfo.passed
                    afterMeasuredCount += 1
                    if afterInfo.passed { afterPassCount += 1 }
                }
            }

            let effectiveTrim = role.isLowFrequency
                ? (channel.effectiveLowFrequencyAlignmentDB ?? channel.levelTrimDB)
                : channel.levelTrimDB
            bankChannels.append(BankChannel(
                s: shortName,
                o: outLabel,
                id: activeFilterID.map { String($0.rawValue.prefix(8)) } ?? "—",
                nt: round2(effectiveTrim),
                isLF: role.isLowFrequency,
                fir: firCurve,
                pre: preCurve,
                post: postCurve,
                after: afterCurve,
                afterLabel: afterLabel?.value(for: snapshot.language),
                afterLabelZh: afterLabel?.zh,
                afterLabelEn: afterLabel?.en,
                afterPassed: afterPassed
            ))
        }
        // Keep preferred front + rear heights first, padding up to 5-6 total so Tab 4 stays legible
        var zoomChannels = preferredZoomChannels
        for fb in fallbackZoomChannels where zoomChannels.count < 5 {
            zoomChannels.append(fb)
        }
        if zoomChannels.count > 6 {
            zoomChannels = Array(zoomChannels.prefix(6))
        }

        // 2. Build LFE (Tab 2, strictly 20-120 Hz)
        let lfeChannel = activeChannels.first { $0.role?.isLowFrequency == true }
        let (lfePayload, lfeKPI, lfeKPITone) = buildLFEPayload(
            channel: lfeChannel,
            stagedLanes: stagedLanes,
            workspace: workspace,
            filterByID: filterByID,
            snapshot: snapshot,
            spectrumLookup: spectrum,
            firLookup: firSpectrum
        )

        // 3. Build Broadband Level & Pink Noise (Tab 4)
        let essReportPost = try? BandLimitedLevelCalibration.estimateBroadbandMatchTrims(
            inputs: essInputs,
            includeActiveFIR: true,
            microphone: snapshot.microphoneCurve
        )
        let essReportPre = try? BandLimitedLevelCalibration.estimateBroadbandMatchTrims(
            inputs: essInputs,
            includeActiveFIR: false,
            microphone: snapshot.microphoneCurve
        )
        let essPostByID = Dictionary(uniqueKeysWithValues: (essReportPost?.channels ?? []).map { ($0.channelID, $0) })
        let essPreByID = Dictionary(uniqueKeysWithValues: (essReportPre?.channels ?? []).map { ($0.channelID, $0) })

        let fullRangeChannels = activeChannels.filter { $0.role?.isLowFrequency == false }
        let trimRows: [TrimComparison] = fullRangeChannels.map { ch in
            TrimComparison(
                s: ch.role?.shortLabel ?? ch.channelName,
                o: "Out \(ch.endpoint.channel)",
                cur: round2(ch.levelTrimDB),
                ess: essPostByID[ch.id].map { round2($0.recommendedTrimDB) }
            )
        }
        let pinkRows = buildLatestPinkLevelRows(
            fullRangeChannels: fullRangeChannels,
            groups: profileGroups,
            essPreByID: essPreByID
        )

        // 4. Build C vs LFE In-Band (Tab 5)
        let (inbandPayload, inbandKPI, inbandKPITone) = buildInBandPayload(
            lfeChannel: lfeChannel,
            groups: profileGroups
        )

        // 5. Build Bass After Crossover (Tab 1 — ALL managed mains dynamically!)
        let (xoverPayload, xoverKPI, xoverKPITone) = buildXoverPayload(
            activeChannels: activeChannels,
            lfeChannel: lfeChannel,
            bassSettings: snapshot.bassSettings,
            groups: profileGroups,
            language: snapshot.language
        )

        // 6. Build Header Metadata & KPIs
        let lang = snapshot.language
        let levelKPI: BiText
        let levelKPITone: String
        if !pinkRows.isEmpty {
            let diffs = pinkRows.compactMap { row -> Double? in
                guard let e = row.essRel else { return nil }
                return abs(row.pinkRel - e)
            }
            if let maxDiff = diffs.max() {
                levelKPI = BiText(
                    zh: "\(pinkRows.count)/\(fullRangeChannels.count) 聲道實測 · 最大差 \(String(format: "%.2f", maxDiff)) dB",
                    en: "\(pinkRows.count)/\(fullRangeChannels.count) ch measured · max Δ \(String(format: "%.2f", maxDiff)) dB"
                )
                levelKPITone = maxDiff <= 1.2 ? "success" : "warning"
            } else {
                levelKPI = BiText(
                    zh: "\(pinkRows.count)/\(fullRangeChannels.count) 聲道已測粉紅噪音",
                    en: "\(pinkRows.count)/\(fullRangeChannels.count) ch pink noise measured"
                )
                levelKPITone = "success"
            }
        } else if let maxDelta = trimRows.compactMap({ r in r.ess.map { abs(r.cur - $0) } }).max() {
            levelKPI = BiText(
                zh: "ESS 500–2k 最大差 \(String(format: "%.2f", maxDelta)) dB",
                en: "ESS 500–2k max Δ \(String(format: "%.2f", maxDelta)) dB"
            )
            levelKPITone = maxDelta <= 1.0 ? "success" : "warning"
        } else {
            levelKPI = BiText(zh: "尚無寬頻配平資料", en: "No broadband level data")
            levelKPITone = "muted"
        }

        let subSummaryBi: BiText
        if let lf = lfeChannel {
            let trim = lf.effectiveLowFrequencyAlignmentDB ?? lf.levelTrimDB
            let polZh = lf.invertPolarity ? L("反相", "Inverted", language: .zhHant) : L("正相", "Normal", language: .zhHant)
            let polEn = lf.invertPolarity ? "Inverted" : "Normal"
            subSummaryBi = BiText(
                zh: String(format: "Out %d: %.2f dB · %.2f ms · %@", lf.endpoint.channel, trim, lf.delayMilliseconds, polZh),
                en: String(format: "Out %d: %.2f dB · %.2f ms · %@", lf.endpoint.channel, trim, lf.delayMilliseconds, polEn)
            )
        } else {
            subSummaryBi = BiText(zh: L("未設定 LFE / SUB", "No LFE / SUB configured", language: .zhHant), en: "No LFE / SUB configured")
        }

        let bankIDBi: BiText
        if let staged = snapshot.stagedBank {
            let short = String(staged.id.uuidString.prefix(8))
            bankIDBi = BiText(zh: short, en: short)
        } else {
            bankIDBi = BiText(zh: L("未掛載", "Not Staged", language: .zhHant), en: "Not Staged")
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        func makeKPI(_ zhTitle: String, _ enTitle: String, _ val: BiText, _ tone: String) -> KPIItem {
            KPIItem(
                title: L(zhTitle, enTitle, language: lang),
                titleZh: zhTitle,
                titleEn: enTitle,
                value: val.value(for: lang),
                valueZh: val.zh,
                valueEn: val.en,
                tone: tone
            )
        }
        let meta = MetaPayload(
            lang: lang.htmlLang,
            profileName: profile.name,
            generatedAt: formatter.string(from: snapshot.generatedAt),
            bankID: bankIDBi.value(for: lang),
            bankIDZh: bankIDBi.zh,
            bankIDEn: bankIDBi.en,
            tapCount: snapshot.stagedBank?.maximumTapCount ?? 0,
            sampleRate: snapshot.stagedBank?.sampleRate ?? activeChannels.first?.endpoint.sampleRate ?? 96_000,
            bankPreTrimDB: bankPreTrimDB.map(round2),
            subSummary: subSummaryBi.value(for: lang),
            subSummaryZh: subSummaryBi.zh,
            subSummaryEn: subSummaryBi.en,
            kpis: [
                makeKPI("LFE FIR After (22.4–90 Hz)", "LFE FIR After (22.4–90 Hz)", lfeKPI, lfeKPITone),
                makeKPI("全頻 500–2,000 Hz 配平", "Full-Range 500–2,000 Hz Level", levelKPI, levelKPITone),
                makeKPI("C vs LFE 帶內配平誤差", "C vs LFE In-Band Delta", inbandKPI, inbandKPITone),
                makeKPI("交越合流驗證覆蓋", "Crossover Verification", xoverKPI, xoverKPITone),
            ]
        )

        return Payload(
            meta: meta,
            lfe: lfePayload,
            bank: BankPayload(f: bankFreqs, ch: bankChannels),
            zoom: ZoomPayload(f: zoomFreqs, ch: zoomChannels, trims: trimRows, pink: pinkRows),
            inband: inbandPayload,
            xover: xoverPayload
        )
    }

    public static func buildJSON(from snapshot: Snapshot) throws -> String {
        let payload = buildPayload(from: snapshot)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(payload)
        guard let json = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "CalibrationSpectrumReportBuilder", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("無法編碼頻譜總覽 JSON。", "Failed to encode Spectrum Explorer JSON.", language: snapshot.language)
            ])
        }
        return json
    }

    // MARK: - Tab 2: LFE Builder

    private static func buildLFEPayload(
        channel: CalibrationChannel?,
        stagedLanes: [FIRPlaybackLaneDeployment],
        workspace: CalibrationWorkspace,
        filterByID: [FIRFilterID: FIRFilterProvenance],
        snapshot: Snapshot,
        spectrumLookup: (MeasurementProvenance) -> ComplexSpectrum?,
        firLookup: (FIRFilterID, [Float]?, Double?) -> FIRMagnitudeSpectrum?
    ) -> (LFEPayload?, BiText, String) {
        guard let ch = channel else {
            return (nil, BiText(zh: "未設定 LFE", en: "No LFE Configured"), "muted")
        }
        let lang = snapshot.language
        let lfeFreqs = logGrid(from: 20.0, to: 119.5, count: 34)
        let speakerID = ch.physicalSpeakerID
        let stagedLane = stagedLanes.first { laneDep in
            guard laneDep.lane.mode == .correction else { return false }
            return matches(laneDep.lane.endpointBinding, ch.endpoint)
                || (speakerID != nil && laneDep.lane.speakerID == speakerID)
        }
        let activeFilterID = stagedLane?.lane.filterID
            ?? workspace.firFilters
                .filter { matches($0.endpointBinding, ch.endpoint) && $0.trialRunID == nil }
                .max(by: { $0.createdAt < $1.createdAt })?.id

        let lfSessions = workspace.measurementSessions.filter {
            (matches($0.endpointBinding, ch.endpoint) || (speakerID != nil && $0.physicalSpeakerID == speakerID))
                && ($0.sweepEndFrequencyHz ?? 500) <= 300
        }.sorted { $0.createdAt < $1.createdAt }

        let beforeSessions = lfSessions.filter { $0.appliedFIRFilterID == nil }
        let afterSessions = lfSessions.filter { $0.appliedFIRFilterID != nil }

        // Latest Before backing the active FIR (or latest Before overall)
        let newBefore: MeasurementProvenance? = activeFilterID
            .flatMap { filterByID[$0]?.measurementSessionID }
            .flatMap { sid in beforeSessions.first { $0.id == sid } }
            ?? beforeSessions.last

        // Optional earlier distinct-level Before session for comparison (e.g., -25 dBFS vs -43 dBFS)
        let oldBefore: MeasurementProvenance? = beforeSessions.last { s in
            guard let nb = newBefore else { return false }
            return s.id != nb.id && abs((s.sweepLevelDBFS ?? 0) - (nb.sweepLevelDBFS ?? 0)) >= 3.0
        }

        // Latest FIR After matching activeFilterID (or latest LF After)
        let latestAfter: MeasurementProvenance? = afterSessions.last { s in
            activeFilterID == nil || s.appliedFIRFilterID == activeFilterID
        } ?? afterSessions.last

        // Normalize LFE room curves around 25-90 Hz median so Before / After align cleanly on 0 dB target
        func normalizedLFE(_ session: MeasurementProvenance) -> [Double]? {
            guard let spec = spectrumLookup(session) else { return nil }
            let raw = sampleTransferDB(spec, at: lfeFreqs, octaveFraction: 12)
            let midVals = zip(lfeFreqs, raw).filter { $0.0 >= 24 && $0.0 <= 90 }.map(\.1).sorted()
            guard !midVals.isEmpty else { return raw }
            let med = midVals[midVals.count / 2]
            return raw.map { round2($0 - med) }
        }

        let newBCurve = newBefore.flatMap(normalizedLFE)
        let oldBCurve = oldBefore.flatMap(normalizedLFE)
        let afterCurve = latestAfter.flatMap(normalizedLFE)

        let newFCurve: [Double]? = activeFilterID.flatMap { fid in
            firLookup(fid, stagedLane?.coefficients, snapshot.stagedBank?.sampleRate)
                .map { sampleMagnitude($0, at: lfeFreqs, octaveFraction: 12) }
        }
        // Optional older LFE filter for comparison
        let oldFilter: FIRFilterProvenance? = workspace.firFilters
            .filter {
                matches($0.endpointBinding, ch.endpoint) && $0.id != activeFilterID && $0.trialRunID == nil
            }
            .sorted { $0.createdAt < $1.createdAt }
            .last { f in
                if let ob = oldBefore { return f.measurementSessionID == ob.id }
                return true
            }
        let oldFCurve: [Double]? = oldFilter.flatMap { f in
            firLookup(f.id, nil, nil).map { sampleMagnitude($0, at: lfeFreqs, octaveFraction: 12) }
        }

        var kpi = BiText(zh: "尚無 LFE After 實測", en: "No LFE After capture")
        var kpiTone = "muted"
        var summaryNote = BiText(
            zh: "Out \(ch.endpoint.channel)（\(ch.role?.shortLabel ?? "LFE")）20–120 Hz 有效掃頻區實測與 FIR 濾波響應。",
            en: "Out \(ch.endpoint.channel) (\(ch.role?.shortLabel ?? "LFE")) 20–120 Hz sweep response and FIR filter magnitude."
        )
        if let aft = afterCurve {
            let bandVals = zip(lfeFreqs, aft).filter { $0.0 >= 22.0 && $0.0 <= 91.0 }.map(\.1)
            if !bandVals.isEmpty {
                let rms = sqrt(bandVals.reduce(0.0) { $0 + $1 * $1 } / Double(bandVals.count))
                let mn = bandVals.min() ?? 0
                let mx = bandVals.max() ?? 0
                let kpiStr = String(format: "RMS %.2f dB (%+.1f / %.1f)", rms, mx, mn)
                kpi = BiText(zh: kpiStr, en: kpiStr)
                kpiTone = rms <= 2.2 ? "success" : "warning"
                summaryNote = BiText(
                    zh: String(format: "22.4–90 Hz 實測 FIR After：RMS %.2f dB（範圍 %+.1f ～ %.1f dB）；20–22.4 Hz 為 FIR 平滑引入過渡區。", rms, mx, mn),
                    en: String(format: "Measured 22.4–90 Hz FIR After: RMS %.2f dB (range %+.1f to %.1f dB); 20–22.4 Hz is the smooth FIR transition ramp.", rms, mx, mn)
                )
            }
        }

        let oldBLabel = oldBefore.map { s in
            BiText(
                zh: String(format: "舊 Before (%.0f dBFS)", s.sweepLevelDBFS ?? 0),
                en: String(format: "Prior Before (%.0f dBFS)", s.sweepLevelDBFS ?? 0)
            )
        }
        let newBLabel = newBefore.map { s in
            BiText(
                zh: String(format: "現行 Before (%.0f dBFS)", s.sweepLevelDBFS ?? 0),
                en: String(format: "Active Before (%.0f dBFS)", s.sweepLevelDBFS ?? 0)
            )
        }
        let afterLabel = latestAfter.map { s in
            BiText(
                zh: String(format: "實測 FIR After (%.0f dBFS · Wet 100%%)", s.sweepLevelDBFS ?? 0),
                en: String(format: "Measured FIR After (%.0f dBFS · Wet 100%%)", s.sweepLevelDBFS ?? 0)
            )
        }
        let newFLabel = activeFilterID.map { fid -> BiText in
            let short = String(fid.rawValue.prefix(8))
            if let pre = filterByID[fid]?.minimumPhaseDesign?.requiredInputTrimDB {
                return BiText(
                    zh: String(format: "現行 FIR (%@ · reqTrim %.1f dB)", short, pre),
                    en: String(format: "Active FIR (%@ · reqTrim %.1f dB)", short, pre)
                )
            }
            return BiText(zh: "現行 FIR (\(short))", en: "Active FIR (\(short))")
        }
        let oldFLabel = oldFilter.map { f -> BiText in
            let short = String(f.id.rawValue.prefix(8))
            if let pre = f.minimumPhaseDesign?.requiredInputTrimDB {
                return BiText(
                    zh: String(format: "舊版 FIR (%@ · reqTrim %.1f dB)", short, pre),
                    en: String(format: "Prior FIR (%@ · reqTrim %.1f dB)", short, pre)
                )
            }
            return BiText(zh: "舊版 FIR (\(short))", en: "Prior FIR (\(short))")
        }

        let payload = LFEPayload(
            channelLabel: "\(ch.role?.shortLabel ?? "LFE") · Out \(ch.endpoint.channel)",
            f: lfeFreqs,
            oldB: oldBCurve,
            oldBLabel: oldBLabel?.value(for: lang),
            oldBLabelZh: oldBLabel?.zh,
            oldBLabelEn: oldBLabel?.en,
            newB: newBCurve,
            newBLabel: newBLabel?.value(for: lang),
            newBLabelZh: newBLabel?.zh,
            newBLabelEn: newBLabel?.en,
            after: afterCurve,
            afterLabel: afterLabel?.value(for: lang),
            afterLabelZh: afterLabel?.zh,
            afterLabelEn: afterLabel?.en,
            oldF: oldFCurve,
            oldFLabel: oldFLabel?.value(for: lang),
            oldFLabelZh: oldFLabel?.zh,
            oldFLabelEn: oldFLabel?.en,
            newF: newFCurve,
            newFLabel: newFLabel?.value(for: lang),
            newFLabelZh: newFLabel?.zh,
            newFLabelEn: newFLabel?.en,
            summaryNote: summaryNote.value(for: lang),
            summaryNoteZh: summaryNote.zh,
            summaryNoteEn: summaryNote.en
        )
        return (payload, kpi, kpiTone)
    }

    // MARK: - Tab 1: Bass After Crossover Builder

    private static func buildXoverPayload(
        activeChannels: [CalibrationChannel],
        lfeChannel: CalibrationChannel?,
        bassSettings: BassManagementPlaybackSettings,
        groups: [MeasurementWorkbenchGroup],
        language: AppLanguage
    ) -> (XoverPayload?, BiText, String) {
        let curD = lfeChannel?.delayMilliseconds ?? 0
        let curP = lfeChannel?.invertPolarity ?? false
        let fcByEndpoint = Dictionary(uniqueKeysWithValues: bassSettings.mains.map { ($0.endpoint, $0.crossoverHz) })

        let fullRangeChannels = activeChannels.filter { $0.role?.isLowFrequency == false }
        var commonFreqs: [Double] = []
        var xoverChannels: [XoverChannel] = []
        var zeroCancelCount = 0

        for ch in fullRangeChannels {
            guard let role = ch.role else { continue }
            let fc = fcByEndpoint[ch.endpoint] ?? 80.0

            // Find the latest group containing BOTH a Main (with takes) and a Sum (with takes) for this channel.
            var bestGroup: MeasurementWorkbenchGroup?
            var bestMain: MeasurementWorkbenchAttempt?
            var bestSub: MeasurementWorkbenchAttempt?
            var bestSum: MeasurementWorkbenchAttempt?

            for group in groups {
                let chAttempts = group.attempts.filter {
                    $0.purpose == .bassAfter && $0.channelID == ch.id && ($0.bassTakes?.isEmpty == false)
                }
                guard !chAttempts.isEmpty else { continue }
                let mains = chAttempts.filter { $0.bassComponent == .main }
                let sums = chAttempts.filter { $0.bassComponent == .sum }
                let subs = chAttempts.filter { $0.bassComponent == .sub }
                // Prefer newest same-context pair where both Main & Sum are usable;
                // fall back to newest same-context pair (transparently labeled as non-PASS).
                var matchedPair: (MeasurementWorkbenchAttempt, MeasurementWorkbenchAttempt)? = nil
                for pu in sums.reversed() where pu.outcome == .usable {
                    if let pm = mains.last(where: { $0.outcome == .usable && $0.contextSignature == pu.contextSignature }) {
                        matchedPair = (pm, pu)
                        break
                    }
                }
                if matchedPair == nil {
                    for pu in sums.reversed() {
                        if let pm = mains.last(where: { $0.contextSignature == pu.contextSignature }) {
                            matchedPair = (pm, pu)
                            break
                        }
                    }
                }
                if let (pm, pu) = matchedPair {
                    bestGroup = group
                    bestMain = pm
                    bestSum = pu
                    bestSub = subs.last(where: { $0.outcome == .usable && $0.contextSignature == pm.contextSignature })
                        ?? subs.last(where: { $0.contextSignature == pm.contextSignature })
                    break
                }
            }

            guard let group = bestGroup,
                  let mainAtt = bestMain, let mainTakes = mainAtt.bassTakes, !mainTakes.isEmpty,
                  let sumAtt = bestSum, let sumTakes = sumAtt.bassTakes, !sumTakes.isEmpty else {
                continue
            }

            let mainComplex = complexAverage(takes: mainTakes)
            let sumComplex = complexAverage(takes: sumTakes)
            guard !mainComplex.isEmpty, mainComplex.count == sumComplex.count else { continue }

            let freqs = mainComplex.map { round2($0.0) }
            if commonFreqs.isEmpty {
                commonFreqs = freqs
            } else if freqs.count != commonFreqs.count {
                continue
            }

            let subComplex: [(Double, Double, Double)]
            let srcBi: BiText
            let gShort = String(group.id.uuidString.prefix(8))
            if let subAtt = bestSub, let subTakes = subAtt.bassTakes, !subTakes.isEmpty {
                let sc = complexAverage(takes: subTakes)
                if sc.count == mainComplex.count {
                    subComplex = sc
                    let allPass = (mainAtt.outcome == .usable && subAtt.outcome == .usable && sumAtt.outcome == .usable)
                    srcBi = BiText(
                        zh: "實測 Main＋SUB · \(Int(fc)) Hz · \(allPass ? "3/3 PASS" : "實測（含超界提示）") · 組 \(gShort)",
                        en: "Measured Main+SUB · \(Int(fc)) Hz · \(allPass ? "3/3 PASS" : "Measured (with warnings)") · Grp \(gShort)"
                    )
                } else {
                    subComplex = zip(sumComplex, mainComplex).map { ($0.0, $0.1 - $1.1, $0.2 - $1.2) }
                    srcBi = BiText(
                        zh: "由 Sum − Main 推導 · \(Int(fc)) Hz · 組 \(gShort)",
                        en: "Derived from Sum − Main · \(Int(fc)) Hz · Grp \(gShort)"
                    )
                }
            } else {
                subComplex = zip(sumComplex, mainComplex).map { ($0.0, $0.1 - $1.1, $0.2 - $1.2) }
                let pairPass = (mainAtt.outcome == .usable && sumAtt.outcome == .usable)
                srcBi = BiText(
                    zh: "由 Sum − Main 推導 · \(Int(fc)) Hz · \(pairPass ? "2/2 PASS" : "實測（部分重測超界）") · 組 \(gShort)",
                    en: "Derived from Sum − Main · \(Int(fc)) Hz · \(pairPass ? "2/2 PASS" : "Measured (repeat warn)") · Grp \(gShort)"
                )
            }

            // Optional earlier Sum comparison from a DIFFERENT delay/context (e.g. old 3.24 ms live sum)
            var oldSumMag: [Double]? = nil
            var oldSumBi: BiText? = nil
            for oldG in groups {
                let oldSums = oldG.attempts.filter {
                    $0.purpose == .bassAfter && $0.channelID == ch.id
                        && $0.bassComponent == .sum
                        && $0.contextSignature != sumAtt.contextSignature
                        && ($0.bassTakes?.isEmpty == false)
                }
                if let oldAtt = oldSums.first(where: { $0.outcome == .usable }) ?? oldSums.first,
                   let oldTakes = oldAtt.bassTakes {
                    let oc = complexAverage(takes: oldTakes)
                    if oc.count == freqs.count {
                        oldSumMag = oc.map { round2(20 * log10(max(1e-15, hypot($0.1, $0.2)))) }
                        let oldShort = String(oldG.id.uuidString.prefix(8))
                        oldSumBi = BiText(
                            zh: "歷史實測合流（組 \(oldShort)）",
                            en: "Prior Measured Sum (Grp \(oldShort))"
                        )
                        break
                    }
                }
            }

            let mMag = mainComplex.map { round2(20 * log10(max(1e-15, hypot($0.1, $0.2)))) }
            let mPh = mainComplex.map { round1(atan2($0.2, $0.1) * 180 / .pi) }
            let sMag = subComplex.map { round2(20 * log10(max(1e-15, hypot($0.1, $0.2)))) }
            let sPh = subComplex.map { round1(atan2($0.2, $0.1) * 180 / .pi) }
            let uMag = sumComplex.map { round2(20 * log10(max(1e-15, hypot($0.1, $0.2)))) }
            let uPh = sumComplex.map { round1(atan2($0.2, $0.1) * 180 / .pi) }

            // Check constructive summation across primary crossover band
            let lo = fc / sqrt(2.0), hi = min(130.0, fc * sqrt(2.0))
            let bandGains = freqs.indices.compactMap { i -> Double? in
                let f = freqs[i]
                guard f >= lo, f <= hi, abs(f - 60.0) > 1.5 else { return nil }
                return uMag[i] - max(mMag[i], sMag[i])
            }
            if !bandGains.isEmpty && (bandGains.min() ?? -99) >= -0.5 {
                zeroCancelCount += 1
            }

            xoverChannels.append(XoverChannel(
                key: "\(role.shortLabel)_out\(ch.endpoint.channel)",
                short: role.shortLabel,
                out: "Out \(ch.endpoint.channel)",
                fc: fc,
                src: srcBi.value(for: language),
                srcZh: srcBi.zh,
                srcEn: srcBi.en,
                m: mMag, mp: mPh,
                s: sMag, sp: sPh,
                u: uMag, up: uPh,
                ou: oldSumMag,
                oldLabel: oldSumBi?.value(for: language),
                oldLabelZh: oldSumBi?.zh,
                oldLabelEn: oldSumBi?.en
            ))
        }

        guard !xoverChannels.isEmpty else {
            return (nil, BiText(zh: "尚無 Bass After 實測", en: "No Bass After captures"), "muted")
        }
        let totalManaged = max(xoverChannels.count, bassSettings.mains.count)
        let kpi = BiText(
            zh: "\(xoverChannels.count)/\(totalManaged) 聲道已測（\(zeroCancelCount) 支零抵消）",
            en: "\(xoverChannels.count)/\(totalManaged) ch measured (\(zeroCancelCount) zero-cancel)"
        )
        let kpiTone = zeroCancelCount >= max(1, xoverChannels.count - 1) ? "success" : "warning"
        return (XoverPayload(curD: round2(curD), curP: curP, f: commonFreqs, channels: xoverChannels), kpi, kpiTone)
    }

    // MARK: - Tab 4: Pink-Noise Level Rows

    private static func buildLatestPinkLevelRows(
        fullRangeChannels: [CalibrationChannel],
        groups: [MeasurementWorkbenchGroup],
        essPreByID: [String: BandLimitedLevelCalibration.BroadbandESSChannelEstimate]
    ) -> [PinkLevelRow] {
        // Pick the latest workbench group that has usable full-range level attempts,
        // and within that group take each channel's LATEST usable attempt (so retakes win).
        let fullIDs = Set(fullRangeChannels.map(\.id))
        guard let latestGroup = groups.first(where: { g in
            g.attempts.contains { $0.purpose == .level && $0.outcome == .usable && $0.levelDBFS != nil && fullIDs.contains($0.channelID) }
        }) else {
            return []
        }

        var latestByID: [String: MeasurementWorkbenchAttempt] = [:]
        for att in latestGroup.attempts where att.purpose == .level && att.outcome == .usable && att.levelDBFS != nil && fullIDs.contains(att.channelID) {
            latestByID[att.channelID] = att
        }
        guard !latestByID.isEmpty else { return [] }

        // Anchor relative level to Front Left (or first measured full-range channel)
        let anchorChannel = fullRangeChannels.first { $0.role == .frontLeft && latestByID[$0.id] != nil }
            ?? fullRangeChannels.first { latestByID[$0.id] != nil }
        guard let anchor = anchorChannel, let anchorPink = latestByID[anchor.id]?.levelDBFS else { return [] }
        let anchorESS = essPreByID[anchor.id]?.preFIRBandDB

        var rows: [PinkLevelRow] = []
        for ch in fullRangeChannels {
            guard let att = latestByID[ch.id], let pinkDBFS = att.levelDBFS else { continue }
            let essRel: Double? = {
                guard let a = anchorESS, let cur = essPreByID[ch.id]?.preFIRBandDB else { return nil }
                return round2(cur - a)
            }()
            rows.append(PinkLevelRow(
                short: ch.role?.shortLabel ?? ch.channelName,
                out: "Out \(ch.endpoint.channel)",
                pinkDBFS: round2(pinkDBFS),
                pinkRel: round2(pinkDBFS - anchorPink),
                essRel: essRel,
                savedTrim: round2(ch.levelTrimDB)
            ))
        }
        return rows
    }

    // MARK: - Tab 5: C vs LFE In-Band Builder

    private static func buildInBandPayload(
        lfeChannel: CalibrationChannel?,
        groups: [MeasurementWorkbenchGroup]
    ) -> (InBandPayload?, BiText, String) {
        // Prefer the saved applied lfeInBandAlignment, or latest usable lfeInBand workbench attempt.
        let report: LFEInBandCalibration.Report? = lfeChannel?.lfeInBandAlignment
            ?? groups.lazy.compactMap { g in
                g.attempts.last(where: { $0.purpose == .lfeInBand && $0.outcome == .usable && $0.lfeInBandReport != nil })?.lfeInBandReport
            }.first

        guard let r = report, !r.bands.isEmpty else {
            return (nil, BiText(zh: "尚未完成帶內校準", en: "In-band not measured"), "muted")
        }
        let fitSet = Set(r.alignmentBandCenters ?? LFEInBandCalibration.defaultAlignmentBandCenters)
        let appliedDB = lfeChannel?.effectiveLowFrequencyAlignmentDB ?? r.trialTrimDB
        let rows: [InBandRow] = r.bands.map { b in
            InBandRow(
                hz: b.frequencyHz,
                cDB: round2(b.referenceMicDBFS),
                lfeDB: round2(b.lowMicDBFS),
                delta: round2(b.deltaDB),
                snrC: round1(b.referenceMinimumSNRDB ?? b.minimumSNRDB),
                snrL: round1(b.lowMinimumSNRDB ?? b.minimumSNRDB),
                spread: round2(b.repeatSpreadDB),
                isFit: fitSet.contains(where: { abs($0 - b.frequencyHz) < 0.25 })
            )
        }
        let fitRows = rows.filter(\.isFit)
        let kpi: BiText
        let kpiTone: String
        if !fitRows.isEmpty {
            let maxAbs = fitRows.map { abs($0.delta) }.max() ?? 0
            let txt = fitRows.map { String(format: "%+.2f", $0.delta) }.joined(separator: " / ") + " dB"
            kpi = BiText(zh: txt, en: txt)
            kpiTone = maxAbs <= 1.5 ? "success" : "warning"
        } else {
            kpi = BiText(
                zh: String(format: "套用 %.2f dB", appliedDB),
                en: String(format: "Applied %.2f dB", appliedDB)
            )
            kpiTone = "muted"
        }
        return (
            InBandPayload(
                appliedDB: round3(appliedDB),
                trialDB: round3(r.trialTrimDB),
                fitBands: Array(fitSet).sorted(),
                bands: rows
            ),
            kpi,
            kpiTone
        )
    }

    // MARK: - Helpers: Session Selection, FIR After Extraction & DSP FFT

    private struct AfterCurveResult {
        var curve: [Double]
        var label: BiText
        var passed: Bool
    }

    private static func selectBeforeSession(
        for channel: CalibrationChannel,
        activeFilterID: FIRFilterID?,
        filterByID: [FIRFilterID: FIRFilterProvenance],
        sessions: [MeasurementProvenance],
        widebandOnly: Bool
    ) -> MeasurementProvenance? {
        if let fid = activeFilterID,
           let filter = filterByID[fid],
           let source = sessions.first(where: { $0.id == filter.measurementSessionID && $0.appliedFIRFilterID == nil }) {
            if !widebandOnly || ((source.sweepStartFrequencyHz ?? 20) <= 50 && (source.sweepEndFrequencyHz ?? 20_000) >= 10_000) {
                return source
            }
        }
        return sessions.filter { s in
            s.appliedFIRFilterID == nil
                && (matches(s.endpointBinding, channel.endpoint)
                    || (channel.physicalSpeakerID != nil && s.physicalSpeakerID == channel.physicalSpeakerID))
                && (!widebandOnly || ((s.sweepStartFrequencyHz ?? 20) <= 50 && (s.sweepEndFrequencyHz ?? 20_000) >= 10_000))
        }.max { $0.createdAt < $1.createdAt }
    }

    private static func extractLatestFIRAfterCurve(
        for channel: CalibrationChannel,
        activeFilterID: FIRFilterID?,
        beforeSession: MeasurementProvenance?,
        sessions: [MeasurementProvenance],
        groups: [MeasurementWorkbenchGroup],
        assetByID: [UUID: CalibrationAsset],
        root: URL,
        mic: MicrophoneCalibrationCurve?,
        freqs: [Double],
        bankPreTrimDB: Double,
        spectrumLookup: (MeasurementProvenance) -> ComplexSpectrum?,
        dftLookup: (Int) -> vDSP.DiscreteFourierTransform<Float>?
    ) -> AfterCurveResult? {
        // 1. Prefer a full persisted FIR After session matching the active filter (e.g. C/R).
        if let afterSession = sessions.filter({ s in
            s.appliedFIRFilterID != nil
                && (activeFilterID == nil || s.appliedFIRFilterID == activeFilterID)
                && (matches(s.endpointBinding, channel.endpoint)
                    || (channel.physicalSpeakerID != nil && s.physicalSpeakerID == channel.physicalSpeakerID))
                && (s.sweepEndFrequencyHz ?? 20_000) >= 10_000
        }).max(by: { $0.createdAt < $1.createdAt }),
           let spec = spectrumLookup(afterSession) {
            // Add channel.levelTrimDB and remove bankPreTrimDB so After aligns with Post-FIR + Trim visual reference
            let preTrim = afterSession.appliedFIRInputTrimDB ?? bankPreTrimDB
            let raw = sampleTransferDB(spec, at: freqs, octaveFraction: 12)
            let aligned = raw.map { round2($0 - preTrim + channel.levelTrimDB) }
            // Check if a matching usable workbench attempt exists
            let isUsable = groups.contains { g in
                g.attempts.contains { $0.purpose == .firAfter && $0.outcome == .usable && $0.sessionIDs.contains(afterSession.id) }
            }
            let snr = afterSession.signalToNoiseDB.map { String(format: "SNR %.1f dB", $0) } ?? ""
            let label = isUsable
                ? BiText(zh: "實測 FIR After · 2/2 PASS (\(snr))", en: "Measured FIR After · 2/2 PASS (\(snr))")
                : BiText(zh: "實測 FIR After (\(snr))", en: "Measured FIR After (\(snr))")
            return AfterCurveResult(curve: aligned, label: label, passed: isUsable)
        }

        // 2. Fallback: raw captures saved by a workbench FIR After attempt (even if SNR < 20 dB gate),
        // transparently labeled as diagnostic raw capture (never PASS!).
        for group in groups {
            guard let att = group.attempts.last(where: {
                $0.purpose == .firAfter && $0.channelID == channel.id && ($0.rawAssetIDs?.count ?? 0) >= 2
            }), let rawIDs = att.rawAssetIDs, rawIDs.count >= 2 else { continue }

            let excAsset = rawIDs.compactMap { assetByID[$0] }.last(where: { $0.kind == .rawSweepExcitation })
            let capAsset = rawIDs.compactMap { assetByID[$0] }.last(where: { $0.kind == .rawMicrophoneCapture })
            let excURL = excAsset.map { root.appendingPathComponent($0.storedFilename) }
                ?? root.appendingPathComponent("\(rawIDs[0].uuidString).amrraw")
            let capURL = capAsset.map { root.appendingPathComponent($0.storedFilename) }
                ?? root.appendingPathComponent("\(rawIDs[1].uuidString).amrraw")
            guard let excRaw = try? RawMeasurementAssetCodec.read(from: excURL),
                  let capRaw = try? RawMeasurementAssetCodec.read(from: capURL),
                  excRaw.samples.count > 1024, capRaw.samples.count > excRaw.samples.count else { continue }

            let sr = excRaw.sampleRate
            let preRoll: Int
            let excStart: Int
            let sweepCount: Int
            let capEnd: Int
            if let before = beforeSession,
               let bStart = before.analysisSweepStartFrame,
               let bCount = before.analysisSweepFrameCount,
               bStart >= 0, bCount > 256,
               bStart + bCount <= excRaw.samples.count {
                preRoll = before.preRollFrames ?? max(0, (capRaw.samples.count - excRaw.samples.count) / 2)
                excStart = bStart
                sweepCount = bCount
                let tail = before.tailFrames ?? Int((0.5 * sr).rounded())
                let defaultEnd = preRoll + excStart + sweepCount + max(0, tail)
                capEnd = min(capRaw.samples.count, before.clockSyncTrailingPilotStartFrame.map { min(preRoll + $0, defaultEnd) } ?? defaultEnd)
            } else {
                preRoll = max(0, (capRaw.samples.count - excRaw.samples.count) / 2)
                excStart = 0
                sweepCount = excRaw.samples.count
                capEnd = min(capRaw.samples.count, preRoll + sweepCount + Int((0.35 * sr).rounded()))
            }
            let capStart = preRoll + excStart
            guard capStart >= 0, capEnd - capStart >= sweepCount else { continue }

            guard let spec = deconvolveSlices(
                excitation: Array(excRaw.samples[excStart..<(excStart + sweepCount)]),
                capture: Array(capRaw.samples[capStart..<capEnd]),
                sampleRate: sr,
                mic: mic,
                dftLookup: dftLookup
            ) else { continue }

            let raw = sampleTransferDB(spec, at: freqs, octaveFraction: 12)
            let aligned = raw.map { round2($0 - bankPreTrimDB + channel.levelTrimDB) }
            return AfterCurveResult(
                curve: aligned,
                label: BiText(
                    zh: "實測 FIR After 原始錄音（未達 20 dB SNR 門檻）",
                    en: "Measured FIR After Raw Capture (below 20 dB SNR gate)"
                ),
                passed: false
            )
        }
        return nil
    }

    private static func buildBroadbandInput(
        channel: CalibrationChannel,
        role: CalibrationChannelRole,
        session: MeasurementProvenance,
        stagedLane: FIRPlaybackLaneDeployment?,
        assetByID: [UUID: CalibrationAsset],
        root: URL
    ) -> BandLimitedLevelCalibration.BroadbandESSInput? {
        var excAsset: CalibrationAsset?
        var capAsset: CalibrationAsset?
        for rawID in session.rawAssetIDs {
            guard let asset = assetByID[rawID] else { continue }
            if asset.kind == .rawSweepExcitation { excAsset = asset }
            else if asset.kind == .rawMicrophoneCapture { capAsset = asset }
        }
        guard let eA = excAsset, let cA = capAsset,
              let excRaw = try? RawMeasurementAssetCodec.read(from: root.appendingPathComponent(eA.storedFilename)),
              let capRaw = try? RawMeasurementAssetCodec.read(from: root.appendingPathComponent(cA.storedFilename)) else {
            return nil
        }
        let preRoll = session.preRollFrames ?? 0
        let sweepStart = session.analysisSweepStartFrame ?? 0
        let sweepCount = session.analysisSweepFrameCount ?? excRaw.samples.count
        let tail = session.tailFrames ?? Int((0.5 * session.sampleRate).rounded())
        let endLimit = session.clockSyncTrailingPilotStartFrame.map { preRoll + $0 }
        return .init(
            channelID: channel.id,
            channelName: channel.channelName,
            role: role,
            sessionID: session.id.rawValue,
            currentTrimDB: channel.levelTrimDB,
            sampleRate: session.sampleRate,
            excitation: excRaw.samples,
            capture: capRaw.samples,
            preRollFrames: preRoll,
            sweepStartFrame: sweepStart,
            sweepFrameCount: sweepCount,
            tailFrames: tail,
            captureEndLimitFrame: endLimit,
            firCoefficients: stagedLane?.coefficients,
            firFilterID: stagedLane?.lane.filterID?.rawValue
        )
    }

    private struct ComplexSpectrum {
        var sampleRate: Double
        var nfft: Int
        var magSq: [Double]
    }

    private struct FIRMagnitudeSpectrum {
        var sampleRate: Double
        var nfft: Int
        var magSq: [Double]
    }

    private static func deconvolveSession(
        _ session: MeasurementProvenance,
        assetByID: [UUID: CalibrationAsset],
        root: URL,
        mic: MicrophoneCalibrationCurve?,
        dftLookup: (Int) -> vDSP.DiscreteFourierTransform<Float>?
    ) -> ComplexSpectrum? {
        var excAsset: CalibrationAsset?
        var capAsset: CalibrationAsset?
        for rawID in session.rawAssetIDs {
            guard let asset = assetByID[rawID] else { continue }
            if asset.kind == .rawSweepExcitation { excAsset = asset }
            else if asset.kind == .rawMicrophoneCapture { capAsset = asset }
        }
        guard let eA = excAsset, let cA = capAsset,
              let excRaw = try? RawMeasurementAssetCodec.read(from: root.appendingPathComponent(eA.storedFilename)),
              let capRaw = try? RawMeasurementAssetCodec.read(from: root.appendingPathComponent(cA.storedFilename)) else {
            return nil
        }
        let preRoll = session.preRollFrames ?? 0
        let sweepStart = session.analysisSweepStartFrame ?? 0
        let sweepCount = session.analysisSweepFrameCount ?? excRaw.samples.count
        let tail = session.tailFrames ?? Int((0.5 * session.sampleRate).rounded())
        guard sweepStart >= 0, sweepCount > 256,
              sweepStart + sweepCount <= excRaw.samples.count,
              preRoll + sweepStart + sweepCount <= capRaw.samples.count else {
            return nil
        }
        let capStart = preRoll + sweepStart
        let defaultEnd = capStart + sweepCount + max(0, tail)
        let capEnd = min(capRaw.samples.count, session.clockSyncTrailingPilotStartFrame.map { min(preRoll + $0, defaultEnd) } ?? defaultEnd)
        guard capEnd - capStart >= sweepCount else { return nil }
        return deconvolveSlices(
            excitation: Array(excRaw.samples[sweepStart..<(sweepStart + sweepCount)]),
            capture: Array(capRaw.samples[capStart..<capEnd]),
            sampleRate: session.sampleRate,
            mic: mic,
            dftLookup: dftLookup
        )
    }

    private static func deconvolveSlices(
        excitation: [Float],
        capture: [Float],
        sampleRate: Double,
        mic: MicrophoneCalibrationCurve?,
        dftLookup: (Int) -> vDSP.DiscreteFourierTransform<Float>?
    ) -> ComplexSpectrum? {
        let required = max(excitation.count, capture.count)
        let nfft = nextPow2(required)
        guard nfft <= 4_194_304,
              let forward = dftLookup(nfft) else { return nil }

        let zeros = Array(repeating: Float.zero, count: nfft)
        var excBuf = zeros
        excBuf.replaceSubrange(0..<excitation.count, with: excitation)
        var capBuf = zeros
        capBuf.replaceSubrange(0..<capture.count, with: capture)
        let mean = capture.reduce(0, +) / Float(max(1, capture.count))
        for i in 0..<capture.count { capBuf[i] -= mean }

        let eSpec = forward.transform(real: excBuf, imaginary: zeros)
        let cSpec = forward.transform(real: capBuf, imaginary: zeros)
        let half = nfft / 2
        let res = sampleRate / Double(nfft)
        var maxESq = 0.0
        for b in 1..<half {
            let er = Double(eSpec.real[b]), ei = Double(eSpec.imaginary[b])
            maxESq = max(maxESq, er * er + ei * ei)
        }
        let reg = max(1e-24, maxESq * 1e-8)
        var magSq = Array(repeating: 0.0, count: half)
        for b in 1..<half {
            let er = Double(eSpec.real[b]), ei = Double(eSpec.imaginary[b])
            let cr = Double(cSpec.real[b]), ci = Double(cSpec.imaginary[b])
            let denom = er * er + ei * ei + reg
            let freq = Double(b) * res
            let micLin = mic.map { pow(10, -$0.correctionDB(at: freq) / 10) } ?? 1.0
            magSq[b] = ((cr * cr + ci * ci) / denom) * micLin
        }
        return ComplexSpectrum(sampleRate: sampleRate, nfft: nfft, magSq: magSq)
    }

    private static func computeFIRSpectrum(
        coefficients: [Float],
        sampleRate: Double,
        dftLookup: (Int) -> vDSP.DiscreteFourierTransform<Float>?
    ) -> FIRMagnitudeSpectrum? {
        guard !coefficients.isEmpty else { return nil }
        let nfft = max(65_536, nextPow2(coefficients.count))
        guard nfft <= 524_288,
              let forward = dftLookup(nfft) else { return nil }
        let zeros = Array(repeating: Float.zero, count: nfft)
        var buf = zeros
        let cnt = min(nfft, coefficients.count)
        buf.replaceSubrange(0..<cnt, with: coefficients.prefix(cnt))
        let spec = forward.transform(real: buf, imaginary: zeros)
        let half = nfft / 2
        var magSq = Array(repeating: 0.0, count: half)
        for b in 0..<half {
            let r = Double(spec.real[b]), im = Double(spec.imaginary[b])
            magSq[b] = r * r + im * im
        }
        return FIRMagnitudeSpectrum(sampleRate: sampleRate, nfft: nfft, magSq: magSq)
    }

    private static func sampleTransferDB(_ spec: ComplexSpectrum, at freqs: [Double], octaveFraction: Double) -> [Double] {
        samplePowerDB(magSq: spec.magSq, sampleRate: spec.sampleRate, nfft: spec.nfft, at: freqs, octaveFraction: octaveFraction)
    }

    private static func sampleMagnitude(_ spec: FIRMagnitudeSpectrum, at freqs: [Double], octaveFraction: Double) -> [Double] {
        samplePowerDB(magSq: spec.magSq, sampleRate: spec.sampleRate, nfft: spec.nfft, at: freqs, octaveFraction: octaveFraction)
    }

    private static func samplePowerDB(
        magSq: [Double],
        sampleRate: Double,
        nfft: Int,
        at freqs: [Double],
        octaveFraction: Double
    ) -> [Double] {
        let res = sampleRate / Double(nfft)
        let half = magSq.count
        let factor = pow(2.0, 0.5 / octaveFraction)
        return freqs.map { f in
            let lo = max(1, Int(floor((f / factor) / res)))
            let hi = min(half - 1, Int(ceil((f * factor) / res)))
            if lo > hi { return -80.0 }
            var sum = 0.0
            for b in lo...hi { sum += magSq[b] }
            let mean = sum / Double(hi - lo + 1)
            return round2(10 * log10(max(1e-20, mean)))
        }
    }

    private static func complexAverage(takes: [BassAcousticTake]) -> [(Double, Double, Double)] {
        guard let first = takes.first, !first.response.isEmpty else { return [] }
        let count = first.response.count
        let validTakes = takes.filter { $0.response.count == count }
        guard !validTakes.isEmpty else { return [] }
        let invN = 1.0 / Double(validTakes.count)
        return (0..<count).map { i in
            var re = 0.0, im = 0.0
            let f = first.response[i].frequencyHz
            for t in validTakes {
                let p = t.response[i]
                let a = pow(10.0, p.magnitudeDB / 20.0)
                let rad = p.phaseDegrees * .pi / 180.0
                re += a * cos(rad)
                im += a * sin(rad)
            }
            return (f, re * invN, im * invN)
        }
    }

    private static func logGrid(from fMin: Double, to fMax: Double, count: Int) -> [Double] {
        guard count > 1 else { return [round2(fMin)] }
        let lo = log10(fMin), span = log10(fMax) - lo
        return (0..<count).map { i in
            round2(pow(10.0, lo + span * Double(i) / Double(count - 1)))
        }
    }

    private static func nextPow2(_ n: Int) -> Int {
        guard n > 1 else { return 2 }
        return 1 << (Int.bitWidth - (n - 1).leadingZeroBitCount)
    }

    private static func matches(_ binding: PhysicalSpeakerEndpointBinding, _ endpoint: CalibrationEndpointID) -> Bool {
        binding.deviceUID == endpoint.deviceUID && binding.channel == endpoint.channel
    }

    private static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    private static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
    private static func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}
