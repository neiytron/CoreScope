import SwiftUI

/// Settings › 열차: the running train in the menu bar, its speed rules and its look.
struct TrainSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MonitorStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    @State private var confirmReset = false

    var body: some View {
        @Bindable var settings = settings
        let train = settings.train
        let value = train.metric.value(in: store.snapshot)
        VStack(spacing: 0) {
            TrainPreview()
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            Divider()
            Form {
                Section {
                    Toggle("메뉴 막대에 열차 표시", isOn: $settings.train.isEnabled)
                    Picker("따라갈 값", selection: $settings.train.metric) {
                        ForEach(TrainMetric.allCases) { Text($0.title).tag($0) }
                    }
                    LabeledContent("현재") {
                        Text(verbatim: "\(train.metric.text(value)) · \(Int(train.currentRules.speed(for: value).rounded())) km/h")
                            .monospacedDigit()
                    }
                }

                Section("속도") {
                    Picker("방식", selection: $settings.train.currentRules.mode) {
                        ForEach(TrainRules.Mode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch train.currentRules.mode {
                    case .steps:
                        ForEach(train.currentRules.steps) { step in
                            StepRow(metric: train.metric, step: stepBinding(step.id), canDelete: train.currentRules.steps.count > 1) {
                                settings.train.currentRules.steps.removeAll { $0.id == step.id }
                            }
                        }
                        Button("구간 추가") { addStep() }
                            .disabled(train.currentRules.steps.count >= 12)
                    case .linear:
                        PointRow(title: String(localized: "최저"), metric: train.metric, step: $settings.train.currentRules.low)
                        PointRow(title: String(localized: "최고"), metric: train.metric, step: $settings.train.currentRules.high)
                    }
                    Toggle("부드럽게 가감속", isOn: $settings.train.smooth)
                }

                Section("모양") {
                    Picker("열차", selection: $settings.train.style) {
                        ForEach(TrainSettings.Style.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("움직임", selection: $settings.train.motion) {
                        ForEach(TrainSettings.Motion.allCases) { Text($0.title).tag($0) }
                    }
                    if train.motion == .train {
                        LabeledContent("달리는 폭") {
                            Slider(value: $settings.train.stageWidth, in: TrainSettings.stageWidthRange, step: 4) { EmptyView() }
                                .frame(width: 200)
                        }
                    }
                    Picker("진행 방향", selection: $settings.train.direction) {
                        ForEach(TrainSettings.Direction.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("선로", isOn: $settings.train.showTrack)
                    Toggle("전주", isOn: $settings.train.showPoles)
                    Toggle("속도선", isOn: $settings.train.showSpeedLines)
                    Picker("색상", selection: $settings.train.colorMode) {
                        ForEach(TrainSettings.ColorMode.allCases) { Text($0.title).tag($0) }
                    }
                }

                Section {
                    Picker("위치", selection: $settings.train.valuePlacement) {
                        ForEach(TrainSettings.ValuePlacement.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if train.valuePlacement != .none {
                        Picker("내용", selection: $settings.train.valueContent) {
                            ForEach(TrainSettings.ValueContent.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                } header: {
                    Text("수치")
                } footer: {
                    HStack {
                        Spacer()
                        Button("기본값으로 재설정…") { confirmReset = true }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 560, height: 720)
        .confirmationDialog("열차 설정을 기본값으로 재설정할까요?", isPresented: $confirmReset) {
            Button("재설정", role: .destructive) { reset() }
        }
    }

    private func stepBinding(_ id: UUID) -> Binding<SpeedStep> {
        Binding(
            get: { settings.train.currentRules.steps.first { $0.id == id } ?? SpeedStep(value: 0, speed: 0) },
            set: { new in
                var rules = settings.train.currentRules
                guard let index = rules.steps.firstIndex(where: { $0.id == id }) else { return }
                rules.steps[index] = new
                rules.steps.sort { $0.value < $1.value }
                settings.train.currentRules = rules
            })
    }

    /// A new range in the middle of the widest gap between thresholds (or between the last one and the top of the
    /// metric's range), at a speed between its neighbours.
    private func addStep() {
        var rules = settings.train.currentRules
        let range = settings.train.metric.range
        let sorted = rules.steps.sorted { $0.value < $1.value }
        var bounds: [(value: Double, speed: Double)] = sorted.map { ($0.value, $0.speed) }
        if bounds.first.map({ $0.value > range.lowerBound }) ?? true { bounds.insert((range.lowerBound, 0), at: 0) }
        bounds.append((range.upperBound, min(SpeedStep.speedRange.upperBound, (sorted.last?.speed ?? 0) + 40)))
        guard let gap = zip(bounds, bounds.dropFirst()).max(by: { ($0.1.value - $0.0.value) < ($1.1.value - $1.0.value) }),
              gap.1.value - gap.0.value >= 1 else { return }
        let value = ((gap.0.value + gap.1.value) / 2).rounded()
        let speed = (((gap.0.speed + gap.1.speed) / 2) / 10).rounded() * 10
        rules.steps.append(SpeedStep(value: value, speed: speed))
        rules.steps.sort { $0.value < $1.value }
        settings.train.currentRules = rules
    }

    /// Back to the defaults, keeping whether the train is shown and what it follows; undoable.
    private func reset() {
        let previous = settings.train
        var fresh = TrainSettings()
        fresh.isEnabled = previous.isEnabled
        fresh.metric = previous.metric
        settings.train = fresh
        undoManager?.registerUndo(withTarget: settings) { $0.train = previous }
        undoManager?.setActionName(String(localized: "기본값으로 재설정"))
    }
}

/// "[ 35 ] % 이상   [ 180 ] km/h   –"
private struct StepRow: View {
    let metric: TrainMetric
    @Binding var step: SpeedStep
    let canDelete: Bool
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ThresholdField(metric: metric, value: $step.value)
            Text(verbatim: metric.unitSymbol).foregroundStyle(.secondary)
            Text("이상").foregroundStyle(.secondary)
            Spacer(minLength: 12)
            SpeedField(speed: $step.speed)
            Button { onDelete() } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .disabled(!canDelete)
                .help("구간 삭제")
        }
    }
}

/// "최저   [ 40 ] °C   [ 30 ] km/h"
private struct PointRow: View {
    let title: String
    let metric: TrainMetric
    @Binding var step: SpeedStep

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer(minLength: 12)
            ThresholdField(metric: metric, value: $step.value)
            Text(verbatim: metric.unitSymbol).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            SpeedField(speed: $step.speed)
        }
    }
}

/// A threshold in the metric's display unit (temperatures in °C or °F as set); stored in natural units.
private struct ThresholdField: View {
    let metric: TrainMetric
    @Binding var value: Double

    var body: some View {
        let isTemperature = metric.unit == .temperature
        TextField("", value: Binding(
            get: { isTemperature ? Fmt.convertTemperature(value) : value },
            set: { new in
                let natural = isTemperature ? Fmt.celsius(fromDisplay: new) : new
                value = min(metric.range.upperBound, max(metric.range.lowerBound, natural))
            }), format: .number.precision(.fractionLength(0...1)))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 64)
    }
}

private struct SpeedField: View {
    @Binding var speed: Double

    var body: some View {
        HStack(spacing: 4) {
            TextField("", value: Binding(
                get: { speed },
                set: { speed = min(SpeedStep.speedRange.upperBound, max(SpeedStep.speedRange.lowerBound, $0.rounded())) }),
                      format: .number.precision(.fractionLength(0)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 52)
            Stepper("", value: $speed, in: SpeedStep.speedRange, step: 10).labelsHidden()
            Text(verbatim: "km/h").foregroundStyle(.secondary)
        }
    }
}

/// The train as it runs now, on simulated light and dark menu bars, moving exactly as the menu bar item does.
private struct TrainPreview: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MonitorStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    /// One renderer shared by the preview's frames.
    private static let renderer = TrainRenderer()
    @State private var clock = PreviewClock()

    /// The motion carried from frame to frame (a class, so advancing it does not invalidate the view).
    final class PreviewClock {
        var motion = TrainMotion()
        var fit = TrainFit()
        var last: Date?

        func advance(to date: Date, target: Double, train: TrainSettings) -> TrainMotion {
            let dt = last.map { min(TrainMotion.maxFrameTime, max(0, date.timeIntervalSince($0))) } ?? 0
            last = date
            motion.advance(by: dt, target: target, settings: train)
            fit.advance(by: dt)
            return motion
        }
    }

    var body: some View {
        let train = settings.train
        let value = train.metric.value(in: store.snapshot)
        let target = train.currentRules.speed(for: value)
        let running = TrainMotion.framesPerSecond(speed: max(target, clock.motion.speed), topSpeed: train.currentRules.topSpeed)
        let settled = aimFit(train, value: value)
        let fps = settled ? running : max(running, TrainFit.fps)
        TimelineView(.animation(minimumInterval: 1 / fps, paused: target <= 0 && clock.motion.speed <= 0 && settled)) { context in
            let motion = clock.advance(to: context.date, target: target, train: train)
            // A speed shown in the car changes from frame to frame.
            let _ = aimFit(train, value: value)
            VStack(spacing: 6) {
                ForEach([true, false], id: \.self) { dark in
                    HStack(spacing: 8) {
                        Spacer()
                        Image(nsImage: render(train, motion: motion, value: value, dark: dark))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(dark ? Color(white: 0.16) : Color(white: 0.92),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("열차 미리보기")
    }

    /// Sizes the car for the value shown now; false while it is still changing length.
    private func aimFit(_ train: TrainSettings, value: Double?) -> Bool {
        let renderer = TrainPreview.renderer
        renderer.fontSize = settings.menuBarFontSize.valuePoints
        let text = train.valuePlacement == .inside ? TrainItem.valueText(train, value: value, speed: clock.motion.speed) : nil
        clock.fit.aim(at: text.map(renderer.insideWidth(of:)))
        return clock.fit.isSettled
    }

    private func render(_ train: TrainSettings, motion: TrainMotion, value: Double?, dark: Bool) -> NSImage {
        let renderer = TrainPreview.renderer
        renderer.fontSize = settings.menuBarFontSize.valuePoints
        let scale = max(1, displayScale)
        let frame = TrainRenderer.Frame(distance: (motion.distance * scale).rounded() / scale, speed: motion.speed,
                                        topSpeed: train.currentRules.topSpeed,
                                        text: TrainItem.valueText(train, value: value, speed: motion.speed),
                                        widestText: TrainItem.widestText(train),
                                        valueWidth: clock.fit.width.map { ($0 * scale).rounded() / scale },
                                        accent: train.metric.accent)
        let image = renderer.image(train, frame: frame, dark: dark)
        guard image.isTemplate else { return image }
        // Template images are tinted by the menu bar; do the same here.
        return image.tinted(dark ? .white : .black)
    }
}
