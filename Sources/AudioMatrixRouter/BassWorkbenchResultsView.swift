import AudioMatrixCore
import SwiftUI

struct BassWorkbenchResultsView: View {
    @ObservedObject var calibration: CalibrationWorkspaceStore
    @ObservedObject var router: RouterStore
    @Environment(\.appLanguage) private var appLanguage
    var targets: [LevelCalibrationTarget]
    var options: WorkbenchMeasurementOptions
    var canStart: Bool
    var showCorrection: () -> Void
    @State private var optimizationByChannel: [String: CrossoverPhaseOptimizer.Result] = [:]
    @State private var jointOptimization: CrossoverPhaseOptimizer.Result?
    @State private var optimizationError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let humNote = options.mainsHumExclusion.shortNote {
                Label(L("手動選項作用中：\(humNote)（不影響實際播放或 Raw 錄音保存）。",
                        "Manual option active: \(humNote) (does not affect live playback or Raw Capture storage).",
                        language: appLanguage),
                      systemImage: "waveform.badge.minus")
                    .font(.interfaceCaption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if targets.count > 1 {
                jointOptimizerSection
            }
            ForEach(targets, id: \.channelID) { target in
                GroupBox("\(target.displayName) → SUB · \(calibration.bassCrossover(router: router, channelID: target.channelID) ?? 0, specifier: "%.1f") Hz") {
                    VStack(alignment: .leading, spacing: 9) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                Button(L("只量這組全部三項（發聲）", "Measure All 3 Components (Audio)", language: appLanguage)) {
                                    start(target, component: nil)
                                }
                                    .disabled(!canStart)
                                Button(L("前往輸出校正", "Open Output Correction", language: appLanguage), action: showCorrection)
                                    .disabled(calibration.isAnyCalibrationActive)
                                Button(L("計算交越 Delay／極性建議（離線）",
                                         "Compute Crossover Delay / Polarity Advice (Offline)",
                                         language: appLanguage)) {
                                    computeOptimization(for: [target.channelID], joint: false)
                                }
                                .disabled(calibration.isAnyCalibrationActive)
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Button(L("只量這組全部三項（發聲）", "Measure All 3 Components (Audio)", language: appLanguage)) {
                                        start(target, component: nil)
                                    }
                                        .disabled(!canStart)
                                    Button(L("前往輸出校正", "Open Output Correction", language: appLanguage), action: showCorrection)
                                        .disabled(calibration.isAnyCalibrationActive)
                                }
                                Button(L("計算交越 Delay／極性建議（離線）",
                                         "Compute Crossover Delay / Polarity Advice (Offline)",
                                         language: appLanguage)) {
                                    computeOptimization(for: [target.channelID], joint: false)
                                }
                                .disabled(calibration.isAnyCalibrationActive)
                            }
                        }
                        ForEach(BassAcousticComponent.allCases) { component in
                            componentRow(target, component: component)
                        }
                        if let report = calibration.bassWorkbenchReport(router: router, target: target, options: options) {
                            Label(report.detail, systemImage: report.passed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .font(.interfaceCaption).foregroundStyle(report.passed ? Color.green : Color.orange)
                                .textSelection(.enabled)
                            if !report.measured.isEmpty {
                                BassAcousticResponseChart(report: report).frame(height: 200)
                            }
                        }
                        if let opt = optimizationByChannel[target.channelID] {
                            optimizerResultCard(opt)
                        }
                    }.padding(7)
                }
            }
            if let optimizationError {
                Label(optimizationError, systemImage: "info.circle")
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .onChange(of: calibration.workbenchGroupID) { _, _ in
            optimizationByChannel = [:]
            jointOptimization = nil
            optimizationError = nil
        }
        .onChange(of: options.mainsHumExclusion) { _, _ in
            optimizationByChannel = [:]
            jointOptimization = nil
            optimizationError = nil
        }
    }

    private var jointOptimizerSection: some View {
        GroupBox(L("多主聲道聯合交越相位／Delay 建議（離線複數推算）",
                   "Multi-Main Joint Crossover Phase / Delay Advice (Offline Complex Solver)",
                   language: appLanguage)) {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Button(L("聯合最佳化所有已量測主聲道（離線）",
                                 "Jointly Optimize All Measured Mains (Offline)",
                                 language: appLanguage)) {
                            computeOptimization(for: targets.map(\.channelID), joint: true)
                        }
                        .disabled(calibration.isAnyCalibrationActive)
                        Text(L("共用同一顆 SUB 時，同時考量多支主聲道的交越相位抵消；不發聲、不自動套用。",
                               "Balances crossover phase cancellation across multiple mains sharing one SUB; silent and not auto-applied.",
                               language: appLanguage))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Button(L("聯合最佳化所有已量測主聲道（離線）",
                                 "Jointly Optimize All Measured Mains (Offline)",
                                 language: appLanguage)) {
                            computeOptimization(for: targets.map(\.channelID), joint: true)
                        }
                        .disabled(calibration.isAnyCalibrationActive)
                        Text(L("共用同一顆 SUB 時，同時考量多支主聲道的交越相位抵消；不發聲、不自動套用。",
                               "Balances crossover phase cancellation across multiple mains sharing one SUB; silent and not auto-applied.",
                               language: appLanguage))
                            .font(.interfaceCaption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let jointOptimization {
                    optimizerResultCard(jointOptimization)
                }
            }.padding(7)
        }
    }

    private func optimizerResultCard(_ result: CrossoverPhaseOptimizer.Result) -> some View {
        let changed = result.recommended.delayMS != result.current.delayMS
            || result.recommended.invertPolarity != result.current.invertPolarity
        let currentLabel = String(
            format: L("目前 SUB：%.2f ms · %@", "Current SUB: %.2f ms · %@", language: appLanguage),
            result.current.delayMS,
            result.current.invertPolarity
                ? L("反相", "Inverted", language: appLanguage)
                : L("正相", "Normal", language: appLanguage)
        )
        let recommendedLabel = String(
            format: L("建議 SUB：%.2f ms（%+.2f ms）· %@", "Recommended SUB: %.2f ms (%+.2f ms) · %@", language: appLanguage),
            result.recommended.delayMS,
            result.recommended.deltaDelayMS,
            result.recommended.invertPolarity
                ? L("反相", "Inverted", language: appLanguage)
                : L("正相", "Normal", language: appLanguage)
        )
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Label(L("離線複數相位建議", "Offline Complex Phase Advice", language: appLanguage),
                          systemImage: "waveform.path.ecg")
                        .font(.interfaceCaption.weight(.semibold))
                    Text(result.subSource.label)
                        .font(.interfaceCaption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                VStack(alignment: .leading, spacing: 4) {
                    Label(L("離線複數相位建議", "Offline Complex Phase Advice", language: appLanguage),
                          systemImage: "waveform.path.ecg")
                        .font(.interfaceCaption.weight(.semibold))
                    Text(result.subSource.label)
                        .font(.interfaceCaption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
            }
            Text(result.summary)
                .font(.interfaceCaption)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text(currentLabel)
                    Text("→")
                    Text(recommendedLabel).fontWeight(.semibold)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(currentLabel)
                    Text("→ \(recommendedLabel)").fontWeight(.semibold)
                }
            }
            .font(.interfaceCaption.monospacedDigit())
            if changed {
                Button(L("套用建議至 SUB 輸出校正（須重測 Bass After）",
                         "Apply Advice to SUB Output Correction (Retake Bass After Required)",
                         language: appLanguage)) {
                    do {
                        try calibration.applyCrossoverPhaseRecommendation(router: router, candidate: result.recommended)
                        optimizationByChannel = [:]
                        jointOptimization = nil
                        optimizationError = nil
                    } catch {
                        optimizationError = error.localizedDescription
                    }
                }
                .disabled(calibration.isAnyCalibrationActive || calibration.isBackupRestoreBlocked)
            }
            Text(result.advisoryNote)
                .font(.interfaceCaption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func computeOptimization(for channelIDs: [String], joint: Bool) {
        optimizationError = nil
        do {
            let result = try calibration.crossoverPhaseOptimization(
                router: router,
                channelIDs: channelIDs,
                options: options
            )
            if joint {
                jointOptimization = result
            } else if let first = channelIDs.first {
                optimizationByChannel[first] = result
            }
        } catch {
            optimizationError = error.localizedDescription
        }
    }
    private func componentRow(_ target: LevelCalibrationTarget, component: BassAcousticComponent) -> some View {
        let attempt = calibration.workbenchGroup?.attempts.last { $0.purpose == .bassAfter
            && $0.positionID == calibration.activeProfile.measurementPositionID && $0.channelID == target.channelID
            && $0.bassComponent == component }
        let current = attempt?.contextSignature == calibration.workbenchContext(router: router, target: target,
            purpose: .bassAfter, options: options)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(component.title).frame(width: 155, alignment: .leading)
                Text(attempt == nil
                    ? L("未量測", "Not Measured", language: appLanguage)
                    : !current
                        ? L("條件不同／歷史", "Different Conditions / Stale", language: appLanguage)
                        : attempt?.outcome == .usable
                            ? L("2/2 品質可用", "2/2 Usable Quality", language: appLanguage)
                            : L("待補量／處理中", "Needs Retake / In Progress", language: appLanguage))
                    .foregroundStyle(current && attempt?.outcome == .usable ? Color.green : Color.orange)
                Spacer()
                Button(L("只補此項 ×2（發聲）", "Retake ×2 (Audio)", language: appLanguage)) {
                    start(target, component: component)
                }.disabled(!canStart)
            }
            if let attempt { Text(attempt.detail).font(.interfaceCaption2).foregroundStyle(.secondary).textSelection(.enabled) }
            if let receipt = attempt?.bassPlaybackReceipt {
                DisclosureGroup(L("實際播放／音量收據", "Live Playback / Volume Receipt", language: appLanguage)) {
                    Text(receipt).font(.interfaceCaption2.monospaced()).textSelection(.enabled)
                }
            }
        }.font(.interfaceCaption)
            .help(L("此按鈕只更新這組主聲道→SUB 的所選項目，不清掉其他兩項或其他主聲道。最新失敗不會被舊 PASS 掩蓋；播放／量測條件改變時不能與舊資料混算。",
                    "Updates only the selected component for this Main → SUB pair without clearing the other two components or other mains. Recent failures are never masked by a prior PASS; captures under changed playback/measurement conditions cannot be mixed with older data.",
                    language: appLanguage))
    }
    private func start(_ target: LevelCalibrationTarget, component: BassAcousticComponent?) {
        var selected = options; selected.bassComponent = component
        calibration.startWorkbench(router: router, requested: [target], options: selected)
    }
}

struct BassAcousticResponseChart: View {
    var report: BassAcousticReport
    @Environment(\.appLanguage) private var appLanguage
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(L("主聲道", "Main", language: appLanguage)).foregroundStyle(.cyan); Text("SUB").foregroundStyle(.orange)
                Text(L("複數預測（虛線）", "Complex Prediction (Dashed)", language: appLanguage)).foregroundStyle(.purple)
                Text(L("實測合流", "Measured Sum", language: appLanguage)).foregroundStyle(.green)
            }.font(.interfaceCaption2)
            Canvas { context, size in
                let series: [([CalibrationFrequencyPoint],Color,Bool)] = [
                    (report.main,.cyan,false),(report.sub,.orange,false),
                    (report.predicted,.purple,true),(report.measured,.green,false)]
                let values = series.flatMap { $0.0.map(\.magnitudeDB) }.filter(\.isFinite)
                let bottom = floor((values.min() ?? -40)/10)*10
                let top = max(bottom+20,ceil((values.max() ?? 10)/10)*10)
                let width = max(1,size.width-44), height = max(1,size.height-22)
                func x(_ hz: Double) -> Double { 40+log(hz/20)/log(20)*width }
                func y(_ db: Double) -> Double { (top-db)/(top-bottom)*height }
                for db in stride(from: bottom, through: top, by: 10) {
                    var line = Path(); line.move(to: .init(x:40,y:y(db))); line.addLine(to:.init(x:size.width,y:y(db)))
                    context.stroke(line, with:.color(.secondary.opacity(0.18)))
                    context.draw(Text(String(format:"%.0f",db)).font(.system(size:10)).foregroundStyle(.secondary), at:.init(x:19,y:y(db)))
                }
                for hz in [20.0,40,80,160,400] {
                    context.draw(Text(String(format:"%.0f Hz",hz)).font(.system(size:10)).foregroundStyle(.secondary), at:.init(x:x(hz),y:height+12))
                }
                for (points,color,dashed) in series {
                    var path = Path(); var first = true
                    for p in points where p.frequencyHz >= 20 && p.frequencyHz <= 400 && p.magnitudeDB.isFinite {
                        let point = CGPoint(x:x(p.frequencyHz),y:y(p.magnitudeDB))
                        if first { path.move(to:point); first = false } else { path.addLine(to:point) }
                    }
                    context.stroke(path, with:.color(color), style: StrokeStyle(lineWidth:1.5,dash:dashed ? [5,3] : []))
                }
            }
        }.help(L("縱軸為 mic／數位 ESS 的相對傳遞增益 dB，不是絕對 SPL；四條線使用同一音量基準，不分別正規化。紫線是主聲道與 SUB 在共同聲學時間參考下的複數相加，綠線是真正同時播放兩者的量測。",
                 "Vertical axis shows relative mic / digital ESS transfer gain in dB, not absolute SPL; all four traces share one level reference with no per-trace normalization. Purple is the complex sum of Main and SUB under the shared acoustic timing reference; green is the actual simultaneous acoustic measurement.",
                 language: appLanguage))
    }
}
