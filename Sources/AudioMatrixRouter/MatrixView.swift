import AudioMatrixCore
import AppKit
import SwiftUI

struct MatrixView: View {
    @Environment(\.appLanguage) private var appLanguage
    @ObservedObject var store: RouterStore
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("matrixZoom") private var matrixZoom = 1.0
    @AppStorage("matrixMeterDisplayGainDB") private var meterDisplayGainDB = 18.0
    @AppStorage("interfaceTextSizeLevel") private var interfaceTextSizeLevel = 0
    @State private var marqueeStart: MatrixCoordinate?
    @State private var marqueeEnd: MatrixCoordinate?
    @State private var scrollViewport = CGRect(x: 0, y: 0, width: 1_200, height: 760)

    private var zoom: CGFloat {
        CGFloat(matrixZoom * InterfaceTextSizePolicy.layoutScale(for: interfaceTextSizeLevel))
    }
    private var cellWidth: CGFloat { 72 * zoom }
    private var cellHeight: CGFloat { 40 * zoom }
    private var outputHeaderWidth: CGFloat { max(190, 260 * zoom) }
    private var inputHeaderHeight: CGFloat { max(92, 128 * zoom) }
    private var visibleInputs: [Int] {
        (0..<store.inputChannelCount).filter { !store.hiddenInputChannels.contains($0) }
    }
    private var visibleOutputs: [Int] {
        (0..<store.outputChannelCount).filter { !store.hiddenOutputChannels.contains($0) }
    }

    var body: some View {
        VStack(spacing: 10) {
            MatrixRoutingProfilesView(store: store)
            inspector
            Divider()
            ScrollView([.horizontal, .vertical]) {
                matrixCanvas.padding(12)
            }
            .onScrollGeometryChange(for: CGRect.self) { geometry in
                geometry.visibleRect
            } action: { _, visibleRect in
                scrollViewport = visibleRect
            }
            .background(Color.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
        }
        .padding()
    }

    private var inspector: some View {
        VStack(spacing: 9) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Crosspoint")
                        .font(.interfaceCaption)
                        .foregroundStyle(.secondary)
                    Text(selectionTitle)
                        .font(.interfaceHeadline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                Toggle(
                    "Safe Sum",
                    isOn: Binding(
                        get: { store.configuration.safeSumEnabled },
                        set: { store.setSafeSumEnabled($0) }
                    )
                )
                .toggleStyle(.switch)
                .font(.interfaceCaption.weight(.semibold))
                .help(L("每個 OUT 的 Σ|gain| 超過 1 時，按比例衰減整列；不會自動補回音量。", "When Σ|gain| for an OUT exceeds 1, scales the entire row down proportionally; never boosts volume back automatically.", language: appLanguage))
                channelVisibilityMenu
                zoomControl
                Menu("Matrix") {
                    Button(L("重設為 1:1", "Reset to 1:1", language: appLanguage)) { store.resetIdentity() }
                    Button(L("全部清除", "Clear All", language: appLanguage), role: .destructive) { store.clearMatrix() }
                }
            }

            HStack(spacing: 12) {
                Slider(
                    value: Binding(
                        get: { Double(store.selectedDecibels) },
                        set: { store.setSelectedGain(decibels: Float($0)) }
                    ),
                    in: Double(GainScale.silenceDB)...6,
                    step: 0.5
                )
                .frame(minWidth: 240)
                Text(gainText(store.selectedGain))
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 72, alignment: .trailing)
                Toggle(
                    L("反相", "Inverted", language: appLanguage),
                    isOn: Binding(
                        get: { store.selectedIsInverted },
                        set: { store.setSelectedPhaseInverted($0) }
                    )
                )
                .toggleStyle(.switch)
                Button(L("靜音", "Mute", language: appLanguage)) {
                    store.setSelectedLinearGain(0)
                }
                Button("0 dB") {
                    store.setSelectedLinearGain(1)
                }
                Spacer()
                Text(L("拖曳框選 · Control-click 格子切換 · 標題隱藏", "Drag to marquee-select · Control-click cell to toggle · Control-click header to hide", language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Label(L("Meter 視覺增益", "Meter Visual Gain", language: appLanguage), systemImage: "waveform.path")
                    .font(.interfaceCaption.weight(.medium))
                Slider(value: $meterDisplayGainDB, in: 0...48, step: 1)
                    .frame(width: 220)
                Text("+\(Int(meterDisplayGainDB)) dB")
                    .font(.interfaceCaption.monospacedDigit())
                    .frame(width: 54, alignment: .trailing)
                Button(L("重設", "Reset", language: appLanguage)) { meterDisplayGainDB = 18 }
                    .buttonStyle(.borderless)
                Text(L("只改變 Meter 顯示，不影響聲音", "Changes meter display only; does not affect audio", language: appLanguage))
                    .font(.interfaceCaption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            if store.configuration.safeSumEnabled {
                Label(
                    L("Safe Sum：每個 OUT 固定 Σ|gain| ≤ 1；只做線性衰減，不做 limiter、壓縮或自動增益。", "Safe Sum: enforces Σ|gain| ≤ 1 per OUT using linear attenuation only—no limiter, compression, or auto-gain.", language: appLanguage),
                    systemImage: "checkmark.shield.fill"
                )
                .font(.interfaceCaption2)
                .foregroundStyle(.green)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var channelVisibilityMenu: some View {
        Menu {
            Button(L("隱藏目前輸入：IN \(store.selectedCell.input + 1)", "Hide Current Input: IN \(store.selectedCell.input + 1)", language: appLanguage)) {
                store.hideSelectedInputChannel()
            }
            .disabled(visibleInputs.count <= 1)
            Button(L("隱藏目前輸出：OUT \(store.selectedCell.output + 1)", "Hide Current Output: OUT \(store.selectedCell.output + 1)", language: appLanguage)) {
                store.hideSelectedOutputChannel()
            }
            .disabled(visibleOutputs.count <= 1)
            Divider()
            Button(L("隱藏沒有 routing 的聲道", "Hide Unrouted Channels", language: appLanguage)) { store.hideUnroutedChannels() }
            Button(L("顯示全部聲道", "Show All Channels", language: appLanguage)) { store.showAllChannels() }
            if !store.inputVisibilityGroups.isEmpty {
                Divider()
                Text(L("輸入裝置", "Input Devices", language: appLanguage))
                ForEach(store.inputVisibilityGroups) { group in
                    Toggle(
                        "\(group.name) · \(group.channels.count) ch",
                        isOn: Binding(
                            get: { store.isInputGroupVisible(group) },
                            set: { store.setInputGroup(group, visible: $0) }
                        )
                    )
                }
            }
            if !store.outputVisibilityGroups.isEmpty {
                Divider()
                Text(L("輸出裝置", "Output Devices", language: appLanguage))
                ForEach(store.outputVisibilityGroups) { group in
                    Toggle(
                        "\(group.name) · \(group.channels.count) ch",
                        isOn: Binding(
                            get: { store.isOutputGroupVisible(group) },
                            set: { store.setOutputGroup(group, visible: $0) }
                        )
                    )
                }
            }
        } label: {
            Label(
                L("顯示 \(visibleInputs.count)/\(store.inputChannelCount) IN · \(visibleOutputs.count)/\(store.outputChannelCount) OUT", "Showing \(visibleInputs.count)/\(store.inputChannelCount) IN · \(visibleOutputs.count)/\(store.outputChannelCount) OUT", language: appLanguage),
                systemImage: "eye"
            )
        }
    }

    private var zoomControl: some View {
        HStack(spacing: 6) {
            Button {
                matrixZoom = max(0.6, matrixZoom - 0.1)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            Slider(value: $matrixZoom, in: 0.6...1.6, step: 0.1)
                .frame(width: 100)
            Button {
                matrixZoom = min(1.6, matrixZoom + 0.1)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            Text("\(Int(matrixZoom * 100))%")
                .font(.interfaceCaption.monospacedDigit())
                .frame(width: 40, alignment: .trailing)
        }
        .accessibilityLabel(L("Matrix 縮放", "Matrix Zoom", language: appLanguage))
    }

    private var matrixCanvas: some View {
        let width = outputHeaderWidth + CGFloat(visibleInputs.count) * cellWidth
        let height = inputHeaderHeight + CGFloat(visibleOutputs.count) * cellHeight
        let viewport = scrollViewport
            .offsetBy(dx: -12, dy: -12)
            .insetBy(dx: -cellWidth, dy: -cellHeight)
        let inputPositions = inputDrawingRange(in: viewport)
        let outputPositions = outputDrawingRange(in: viewport)
        let staticSnapshot = MatrixStaticCanvasSnapshot(
            inputLabels: store.inputLabels,
            outputLabels: store.outputLabels,
            matrixGains: store.configuration.matrixGains,
            inputChannelCount: store.inputChannelCount,
            visibleInputs: visibleInputs,
            visibleOutputs: visibleOutputs,
            inputPositions: inputPositions,
            outputPositions: outputPositions,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            outputHeaderWidth: outputHeaderWidth,
            inputHeaderHeight: inputHeaderHeight,
            zoom: zoom
        )
        return ZStack(alignment: .topLeading) {
            MatrixStaticCanvas(snapshot: staticSnapshot)
                .equatable()
                .allowsHitTesting(false)

            if scenePhase == .active {
                MatrixMeterLayer(
                    meters: store.meters,
                    visibleInputs: visibleInputs,
                    visibleOutputs: visibleOutputs,
                    inputPositions: inputPositions,
                    outputPositions: outputPositions,
                    cellWidth: cellWidth,
                    cellHeight: cellHeight,
                    outputHeaderWidth: outputHeaderWidth,
                    inputHeaderHeight: inputHeaderHeight,
                    zoom: zoom,
                    displayGainDB: meterDisplayGainDB
                )
                .allowsHitTesting(false)
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }

            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: true) { context, _ in
                drawSelection(
                    in: &context,
                    inputPositions: inputPositions,
                    outputPositions: outputPositions
                )
                drawMarquee(in: &context)
            }
            .contentShape(Rectangle())
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .gesture(
            SpatialTapGesture(count: 1).onEnded { value in
                handleTap(at: value.location, toggle: false)
            }
        )
        .simultaneousGesture(
            SpatialTapGesture(count: 2).onEnded { value in
                handleTap(at: value.location, toggle: true)
            }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .local)
                .onChanged { value in
                    guard let start = coordinate(at: value.startLocation),
                          let end = coordinate(at: value.location) else { return }
                    marqueeStart = start
                    marqueeEnd = end
                }
                .onEnded { _ in
                    commitMarqueeSelection()
                    marqueeStart = nil
                    marqueeEnd = nil
                }
        )
        .contextMenu {
            Button(L("隱藏所選 IN（\(store.selectedInputChannels.count)）", "Hide Selected IN (\(store.selectedInputChannels.count))", language: appLanguage)) {
                store.hideSelectedInputChannels()
            }
            Button(L("隱藏所選 OUT（\(store.selectedOutputChannels.count)）", "Hide Selected OUT (\(store.selectedOutputChannels.count))", language: appLanguage)) {
                store.hideSelectedOutputChannels()
            }
            Button(L("隱藏所選 IN 與 OUT", "Hide Selected IN & OUT", language: appLanguage)) {
                store.hideSelectedInputAndOutputChannels()
            }
            Divider()
            Button(L("顯示全部聲道", "Show All Channels", language: appLanguage)) { store.showAllChannels() }
        }
    }

    private func inputDrawingRange(in viewport: CGRect) -> Range<Int> {
        guard !visibleInputs.isEmpty,
              viewport.maxX >= outputHeaderWidth,
              viewport.minX <= outputHeaderWidth + CGFloat(visibleInputs.count) * cellWidth else {
            return 0..<0
        }
        let first = max(0, Int(floor((viewport.minX - outputHeaderWidth) / cellWidth)))
        let last = min(
            visibleInputs.count,
            Int(ceil((viewport.maxX - outputHeaderWidth) / cellWidth)) + 1
        )
        return min(first, last)..<max(first, last)
    }

    private func outputDrawingRange(in viewport: CGRect) -> Range<Int> {
        guard !visibleOutputs.isEmpty,
              viewport.maxY >= inputHeaderHeight,
              viewport.minY <= inputHeaderHeight + CGFloat(visibleOutputs.count) * cellHeight else {
            return 0..<0
        }
        let first = max(0, Int(floor((viewport.minY - inputHeaderHeight) / cellHeight)))
        let last = min(
            visibleOutputs.count,
            Int(ceil((viewport.maxY - inputHeaderHeight) / cellHeight)) + 1
        )
        return min(first, last)..<max(first, last)
    }

    private func drawSelection(
        in context: inout GraphicsContext,
        inputPositions: Range<Int>,
        outputPositions: Range<Int>
    ) {
        let selectedInputs = store.selectedInputChannels
        let selectedOutputs = store.selectedOutputChannels
        for visibleInput in inputPositions {
            let input = visibleInputs[visibleInput]
            guard selectedInputs.contains(input) else { continue }
            let x = outputHeaderWidth + CGFloat(visibleInput) * cellWidth
            context.fill(
                Path(roundedRect: CGRect(x: x + 2, y: 2, width: cellWidth - 4, height: inputHeaderHeight - 4), cornerRadius: 6),
                with: .color(Color.accentColor.opacity(0.10))
            )
        }
        for visibleOutput in outputPositions {
            let output = visibleOutputs[visibleOutput]
            guard selectedOutputs.contains(output) else { continue }
            let y = inputHeaderHeight + CGFloat(visibleOutput) * cellHeight
            context.fill(
                Path(roundedRect: CGRect(x: 2, y: y + 2, width: outputHeaderWidth - 4, height: cellHeight - 4), cornerRadius: 6),
                with: .color(Color.accentColor.opacity(0.10))
            )
        }
        for visibleOutput in outputPositions {
            let output = visibleOutputs[visibleOutput]
            for visibleInput in inputPositions {
                let input = visibleInputs[visibleInput]
                guard store.selectedCells.contains(MatrixCoordinate(input: input, output: output)) else {
                    continue
                }
                let frame = CGRect(
                    x: outputHeaderWidth + CGFloat(visibleInput) * cellWidth + 2,
                    y: inputHeaderHeight + CGFloat(visibleOutput) * cellHeight + 2,
                    width: cellWidth - 4,
                    height: cellHeight - 4
                )
                context.stroke(
                    Path(roundedRect: frame, cornerRadius: max(3, 5 * zoom)),
                    with: .color(Color.accentColor),
                    lineWidth: 2
                )
            }
        }
    }

    private func handleTap(at point: CGPoint, toggle: Bool) {
        if NSEvent.modifierFlags.contains(.control) {
            controlAction(at: point)
            return
        }
        if point.y < inputHeaderHeight, point.x >= outputHeaderWidth {
            let visibleInput = Int((point.x - outputHeaderWidth) / cellWidth)
            if visibleInputs.indices.contains(visibleInput) {
                store.selectCells(inputs: [visibleInputs[visibleInput]], outputs: visibleOutputs)
            }
            return
        }
        if point.x < outputHeaderWidth, point.y >= inputHeaderHeight {
            let visibleOutput = Int((point.y - inputHeaderHeight) / cellHeight)
            if visibleOutputs.indices.contains(visibleOutput) {
                store.selectCells(inputs: visibleInputs, outputs: [visibleOutputs[visibleOutput]])
            }
            return
        }
        guard let coordinate = coordinate(at: point) else { return }
        store.select(input: coordinate.input, output: coordinate.output)
        if toggle { store.toggleUnity(input: coordinate.input, output: coordinate.output) }
    }

    private func coordinate(at point: CGPoint) -> MatrixCoordinate? {
        guard let hit = MatrixHitTesting.crosspoint(
            x: point.x,
            y: point.y,
            outputHeaderWidth: outputHeaderWidth,
            inputHeaderHeight: inputHeaderHeight,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            visibleInputs: visibleInputs,
            visibleOutputs: visibleOutputs
        ) else { return nil }
        return MatrixCoordinate(input: hit.input, output: hit.output)
    }

    private func controlAction(at point: CGPoint) {
        if point.y < inputHeaderHeight, point.x >= outputHeaderWidth {
            let visibleInput = Int((point.x - outputHeaderWidth) / cellWidth)
            if visibleInputs.indices.contains(visibleInput) {
                store.hideInputChannel(visibleInputs[visibleInput])
            }
            return
        }
        if point.x < outputHeaderWidth, point.y >= inputHeaderHeight {
            let visibleOutput = Int((point.y - inputHeaderHeight) / cellHeight)
            if visibleOutputs.indices.contains(visibleOutput) {
                store.hideOutputChannel(visibleOutputs[visibleOutput])
            }
            return
        }
        if let coordinate = coordinate(at: point) {
            store.select(input: coordinate.input, output: coordinate.output)
            store.toggleUnity(input: coordinate.input, output: coordinate.output)
        }
    }

    private func commitMarqueeSelection() {
        guard let start = marqueeStart, let end = marqueeEnd,
              let startInput = visibleInputs.firstIndex(of: start.input),
              let endInput = visibleInputs.firstIndex(of: end.input),
              let startOutput = visibleOutputs.firstIndex(of: start.output),
              let endOutput = visibleOutputs.firstIndex(of: end.output) else { return }
        let inputs = Array(visibleInputs[min(startInput, endInput)...max(startInput, endInput)])
        let outputs = Array(visibleOutputs[min(startOutput, endOutput)...max(startOutput, endOutput)])
        store.selectCells(inputs: inputs, outputs: outputs)
    }

    private func drawMarquee(in context: inout GraphicsContext) {
        guard let start = marqueeStart, let end = marqueeEnd,
              let startInput = visibleInputs.firstIndex(of: start.input),
              let endInput = visibleInputs.firstIndex(of: end.input),
              let startOutput = visibleOutputs.firstIndex(of: start.output),
              let endOutput = visibleOutputs.firstIndex(of: end.output) else { return }
        let minInput = min(startInput, endInput)
        let maxInput = max(startInput, endInput)
        let minOutput = min(startOutput, endOutput)
        let maxOutput = max(startOutput, endOutput)
        let frame = CGRect(
            x: outputHeaderWidth + CGFloat(minInput) * cellWidth,
            y: inputHeaderHeight + CGFloat(minOutput) * cellHeight,
            width: CGFloat(maxInput - minInput + 1) * cellWidth,
            height: CGFloat(maxOutput - minOutput + 1) * cellHeight
        )
        context.fill(Path(frame), with: .color(Color.accentColor.opacity(0.12)))
        context.stroke(Path(frame), with: .color(Color.accentColor), lineWidth: 2)
    }

    private var selectionTitle: String {
        if store.selectedCells.count > 1 {
            return L("已選取 \(store.selectedCells.count) 個 crosspoints", "\(store.selectedCells.count) crosspoints selected", language: appLanguage)
        }
        return "\(store.inputLabels[store.selectedCell.input])  →  \(store.outputLabels[store.selectedCell.output])"
    }

    private func gainText(_ gain: Float) -> String {
        guard abs(gain) > 0.001 else { return "−∞ dB" }
        return String(format: "%+.1f dB", GainScale.decibels(fromLinear: gain))
    }
}

private struct MatrixStaticCanvasSnapshot: Equatable {
    let inputLabels: [String]
    let outputLabels: [String]
    let matrixGains: [Float]
    let inputChannelCount: Int
    let visibleInputs: [Int]
    let visibleOutputs: [Int]
    let inputPositions: Range<Int>
    let outputPositions: Range<Int>
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let outputHeaderWidth: CGFloat
    let inputHeaderHeight: CGFloat
    let zoom: CGFloat
}

private struct MatrixStaticCanvas: View, Equatable {
    let snapshot: MatrixStaticCanvasSnapshot

    var body: some View {
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: true) { context, _ in
            drawHeaders(in: &context)
            drawCrosspoints(in: &context)
        }
    }

    private func drawHeaders(in context: inout GraphicsContext) {
        let labelFont = max(8, 10 * snapshot.zoom)
        context.draw(
            Text("OUTPUT × INPUT").font(.interfaceCaption.weight(.semibold)).foregroundStyle(.secondary),
            in: CGRect(
                x: 6,
                y: snapshot.inputHeaderHeight - 27,
                width: snapshot.outputHeaderWidth - 12,
                height: 20
            )
        )

        for visibleIndex in snapshot.inputPositions {
            let input = snapshot.visibleInputs[visibleIndex]
            guard snapshot.inputLabels.indices.contains(input) else { continue }
            let x = snapshot.outputHeaderWidth + CGFloat(visibleIndex) * snapshot.cellWidth
            context.draw(
                Text(snapshot.inputLabels[input])
                    .font(.system(size: labelFont, weight: .medium))
                    .foregroundStyle(.secondary),
                in: CGRect(
                    x: x + 5,
                    y: 5,
                    width: snapshot.cellWidth - 10,
                    height: snapshot.inputHeaderHeight - 38
                )
            )
            context.draw(
                Text("IN \(input + 1)")
                    .font(.system(size: max(8, 10 * snapshot.zoom), weight: .bold)),
                at: CGPoint(x: x + snapshot.cellWidth / 2, y: snapshot.inputHeaderHeight - 22),
                anchor: .center
            )
        }

        for visibleIndex in snapshot.outputPositions {
            let output = snapshot.visibleOutputs[visibleIndex]
            guard snapshot.outputLabels.indices.contains(output) else { continue }
            let y = snapshot.inputHeaderHeight + CGFloat(visibleIndex) * snapshot.cellHeight
            context.draw(
                Text("OUT \(output + 1)")
                    .font(.system(size: max(8, 10 * snapshot.zoom), weight: .bold)),
                at: CGPoint(x: 8, y: y + 9 * snapshot.zoom),
                anchor: .leading
            )
            let textStart = max(58, 62 * snapshot.zoom)
            context.draw(
                Text(snapshot.outputLabels[output])
                    .font(.system(size: labelFont))
                    .foregroundStyle(.secondary),
                in: CGRect(
                    x: textStart,
                    y: y + 4,
                    width: snapshot.outputHeaderWidth - textStart - 8,
                    height: snapshot.cellHeight - 7
                )
            )
        }
    }

    private func drawCrosspoints(in context: inout GraphicsContext) {
        for visibleOutput in snapshot.outputPositions {
            let output = snapshot.visibleOutputs[visibleOutput]
            for visibleInput in snapshot.inputPositions {
                let input = snapshot.visibleInputs[visibleInput]
                let gainIndex = output * snapshot.inputChannelCount + input
                guard snapshot.matrixGains.indices.contains(gainIndex) else { continue }
                let gain = snapshot.matrixGains[gainIndex]
                let frame = CGRect(
                    x: snapshot.outputHeaderWidth
                        + CGFloat(visibleInput) * snapshot.cellWidth + 2,
                    y: snapshot.inputHeaderHeight
                        + CGFloat(visibleOutput) * snapshot.cellHeight + 2,
                    width: snapshot.cellWidth - 4,
                    height: snapshot.cellHeight - 4
                )
                let active = abs(gain) > 0.001
                let color: Color = gain < -0.001 ? .orange : (active ? .cyan : .gray)
                let radius = max(3, 5 * snapshot.zoom)
                context.fill(
                    Path(roundedRect: frame, cornerRadius: radius),
                    with: .color(color.opacity(active ? 0.78 : 0.10))
                )
                context.stroke(
                    Path(roundedRect: frame, cornerRadius: radius),
                    with: .color(Color.white.opacity(0.07)),
                    lineWidth: 1
                )
                if active, snapshot.cellWidth >= 38 {
                    context.draw(
                        Text(cellText(gain))
                            .font(.system(
                                size: max(8, 10 * snapshot.zoom),
                                weight: .semibold,
                                design: .monospaced
                            )),
                        at: CGPoint(x: frame.midX, y: frame.midY),
                        anchor: .center
                    )
                }
            }
        }
    }

    private func cellText(_ gain: Float) -> String {
        guard abs(gain) > 0.001 else { return "−∞" }
        let prefix = gain < 0 ? "Ø" : ""
        let db = GainScale.decibels(fromLinear: gain)
        if abs(db) < 0.05 { return prefix + "0" }
        return prefix + String(format: "%+.0f", db)
    }
}

private struct MatrixMeterLayer: View {
    @ObservedObject var meters: MatrixMeterStore
    let visibleInputs: [Int]
    let visibleOutputs: [Int]
    let inputPositions: Range<Int>
    let outputPositions: Range<Int>
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let outputHeaderWidth: CGFloat
    let inputHeaderHeight: CGFloat
    let zoom: CGFloat
    let displayGainDB: Double

    var body: some View {
        let snapshot = meters.snapshot
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: true) { context, _ in
            for visibleInput in inputPositions {
                let input = visibleInputs[visibleInput]
                guard snapshot.inputs.indices.contains(input) else { continue }
                let x = outputHeaderWidth + CGFloat(visibleInput) * cellWidth
                drawMeter(
                    snapshot.inputs[input],
                    frame: CGRect(x: x + 7, y: inputHeaderHeight - 14, width: cellWidth - 14, height: 8),
                    in: &context
                )
            }
            for visibleOutput in outputPositions {
                let output = visibleOutputs[visibleOutput]
                guard snapshot.outputs.indices.contains(output) else { continue }
                let y = inputHeaderHeight + CGFloat(visibleOutput) * cellHeight
                drawMeter(
                    snapshot.outputs[output],
                    frame: CGRect(x: 7, y: y + cellHeight - 12, width: 48 * zoom, height: 8),
                    in: &context
                )
            }
        }
    }

    private func drawMeter(_ peak: Float, frame: CGRect, in context: inout GraphicsContext) {
        context.fill(Path(roundedRect: frame, cornerRadius: 4), with: .color(.white.opacity(0.13)))
        let rawDB = peak > 0.000_001 ? 20 * log10(Double(peak)) : -120
        let displayedDB = rawDB + displayGainDB
        let level = min(1, max(0, (displayedDB + 60) / 60))
        let minimumVisibleWidth: CGFloat = rawDB > -120 ? 2 : 0
        let width = max(minimumVisibleWidth, frame.width * CGFloat(level))
        for fraction: CGFloat in [0.25, 0.5, 0.75] {
            let tick = CGRect(
                x: frame.minX + frame.width * fraction,
                y: frame.minY + 1,
                width: 1,
                height: frame.height - 2
            )
            context.fill(Path(tick), with: .color(.white.opacity(0.10)))
        }
        guard width > 0 else { return }
        let color: Color = level > 0.88 ? .red : (level > 0.68 ? .yellow : .green)
        let activeFrame = CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height)
        context.fill(
            Path(roundedRect: activeFrame.insetBy(dx: -2, dy: -2), cornerRadius: 5),
            with: .color(color.opacity(0.18))
        )
        context.fill(Path(roundedRect: activeFrame, cornerRadius: 4), with: .color(color))
        let peakLine = CGRect(
            x: max(frame.minX, activeFrame.maxX - 2),
            y: frame.minY,
            width: 2,
            height: frame.height
        )
        context.fill(Path(peakLine), with: .color(.white.opacity(0.9)))
    }
}
