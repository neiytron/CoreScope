import SwiftUI
import ServiceManagement

// Settings panes. Each is hosted by an NSTabViewController in toolbar style (see AppDelegate).

struct GeneralSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppActions.self) private var actions
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var restartPrompt = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("언어", selection: $settings.appLanguage) {
                    ForEach(AppLanguage.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                .onChange(of: settings.appLanguage) { restartPrompt = true }
            }
            Section("측정") {
                Picker("업데이트 주기", selection: $settings.updateInterval) {
                    Text("0.5초").tag(0.5)
                    Text("1초").tag(1.0)
                    Text("2초").tag(2.0)
                    Text("3초").tag(3.0)
                    Text("5초").tag(5.0)
                }
                Picker("온도 단위", selection: $settings.temperatureUnit) {
                    ForEach(TemperatureUnit.allCases) { Text($0.title).tag($0) }
                }
            }
            Section {
                Toggle("Dock에서 숨기기", isOn: $settings.hideFromDock)
                Toggle("실행 시 메인 창 열기", isOn: $settings.showMainWindowAtLaunch)
                Toggle(isOn: $launchAtLogin) {
                    Text("로그인 시 실행")
                    if let loginError {
                        Text(loginError).foregroundStyle(.red)
                    }
                }
                .onChange(of: launchAtLogin) { _, enabled in
                    do {
                        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        loginError = nil
                    } catch {
                        loginError = error.localizedDescription
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            } header: {
                Text("앱")
            }
            Section {
                Toggle("HID 센서 포함", isOn: $settings.showHIDSensors)
            } header: {
                Text("센서")
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 470)
        .alert("CoreScope를 다시 시작하면 언어가 바뀝니다.", isPresented: $restartPrompt) {
            Button("다시 시작") { actions.relaunch() }
            Button("나중에", role: .cancel) {}
        }
    }
}

struct MenuBarSettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MonitorStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    @State private var selection = Set<UUID>()
    @State private var editing: UUID?
    @State private var confirmReset = false

    var body: some View {
        @Bindable var settings = settings
        VStack(spacing: 0) {
            MenuBarPreview()
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                List(selection: $selection) {
                    ForEach($settings.menuBarItems) { $item in
                        MenuBarItemRow(item: $item, isEditing: Binding(
                            get: { editing == item.id },
                            set: { editing = $0 ? item.id : nil }))
                        .tag(item.id)
                        .contextMenu {
                            Button("옵션…") { editing = item.id }
                            Button("삭제") { remove([item.id]) }
                        }
                    }
                    .onMove { from, to in
                        var items = settings.menuBarItems
                        items.move(fromOffsets: from, toOffset: to)
                        apply(items, action: String(localized: "항목 이동"))
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .onDeleteCommand { remove(selection) }
                .frame(minHeight: 170)
                HStack(spacing: 0) {
                    AddItemMenu { add($0) }
                    Divider().frame(height: 16)
                    Button { remove(selection) } label: { Image(systemName: "minus").frame(width: 22, height: 20) }
                        .buttonStyle(.borderless)
                        .disabled(selection.isEmpty)
                        .help("선택한 항목 삭제")
                    Spacer()
                }
                .padding(.vertical, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)

            Form {
                Section {
                    Picker("배치", selection: $settings.menuBarMode) {
                        ForEach(MenuBarMode.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("글자 크기", selection: $settings.menuBarFontSize) {
                        ForEach(MenuBarFontSize.allCases) { Text($0.title).tag($0) }
                    }
                    LabeledContent("항목 간격") {
                        Slider(value: $settings.menuBarSpacing, in: 0...16, step: 1) { EmptyView() }
                            .frame(width: 200)
                    }
                    // Only the combined item has gaps of its own; separate items are spaced by the menu bar.
                    .disabled(settings.menuBarMode == .separate)
                    Picker("클릭하면", selection: $settings.menuBarClickAction) {
                        ForEach(MenuBarClickAction.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    HStack {
                        Spacer()
                        Button("기본값으로 재설정…") { confirmReset = true }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(height: 250)
        }
        .frame(width: 640, height: 720)
        .confirmationDialog("메뉴 막대 항목을 기본값으로 재설정할까요?", isPresented: $confirmReset) {
            Button("재설정", role: .destructive) { apply(MenuBarItemConfig.defaults, action: String(localized: "기본값으로 재설정")) }
        }
    }

    /// Every list change goes through here so it can be undone.
    private func apply(_ items: [MenuBarItemConfig], action: String) {
        MenuBarUndo.apply(items, to: settings, undoManager: undoManager, action: action)
    }

    private func add(_ item: MenuBarItemConfig) {
        apply(settings.menuBarItems + [item], action: String(localized: "항목 추가"))
        selection = [item.id]
        editing = item.id
    }

    private func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        apply(settings.menuBarItems.filter { !ids.contains($0.id) }, action: ids.count == 1 ? String(localized: "항목 삭제") : String(localized: "항목 \(ids.count)개 삭제"))
        selection.subtract(ids)
    }
}

/// Undoable changes to the menu bar item list (captures only the model and the undo manager).
enum MenuBarUndo {
    static func apply(_ items: [MenuBarItemConfig], to settings: AppSettings, undoManager: UndoManager?, action: String) {
        let previous = settings.menuBarItems
        settings.menuBarItems = items
        undoManager?.registerUndo(withTarget: settings) { target in
            apply(previous, to: target, undoManager: undoManager, action: action)
        }
        undoManager?.setActionName(action)
    }
}

/// "+" menu listing every metric, with sensors grouped by area.
private struct AddItemMenu: View {
    @Environment(MonitorStore.self) private var store
    let onAdd: (MenuBarItemConfig) -> Void

    var body: some View {
        Menu {
            ForEach(MenuBarMetric.categories, id: \.self) { category in
                Section(category) {
                    ForEach(MenuBarMetric.available(on: store.info).filter { $0.category == category && $0 != .sensor }) { metric in
                        Button(metric.title) { onAdd(MenuBarItemConfig(metric: metric)) }
                    }
                }
            }
            Divider()
            SensorMenu(title: String(localized: "개별 센서")) { sensor in
                onAdd(MenuBarItemConfig(metric: .sensor, sensorID: sensor.id, sensorName: sensor.name))
            }
        } label: {
            Image(systemName: "plus").frame(width: 22, height: 20)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("항목 추가")
    }
}

/// Sensors grouped by area, each listing every sensor (no cap).
struct SensorMenu: View {
    @Environment(MonitorStore.self) private var store
    let title: String
    let onPick: (SensorReading) -> Void

    var body: some View {
        let groups = Dictionary(grouping: store.snapshot.sensors, by: \.group)
        Menu(title) {
            ForEach(SensorGroup.allCases, id: \.self) { group in
                if let sensors = groups[group], !sensors.isEmpty {
                    Menu("\(group.title) (\(sensors.count))") {
                        ForEach(sensors.sorted { $0.key < $1.key }) { sensor in
                            Button("\(sensor.name) · \(sensor.key) — \(Fmt.sensorValue(sensor.value, kind: sensor.kind))") { onPick(sensor) }
                        }
                    }
                }
            }
        }
    }
}

private struct MenuBarItemRow: View {
    @Environment(MonitorStore.self) private var store
    @Binding var item: MenuBarItemConfig
    @Binding var isEditing: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $item.isEnabled) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayTitle(liveName: item.sensorID.flatMap { store.sensor($0)?.name }))
                    Text("\(item.style.title) · 레이블 \(item.labelMode.title) · \(item.colorMode.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            Spacer()
            Button("옵션…") { isEditing = true }
                .controlSize(.small)
                .popover(isPresented: $isEditing, arrowEdge: .trailing) {
                    MenuBarItemEditor(item: $item)
                        .padding(16)
                        .frame(width: 380)
                }
        }
        .padding(.vertical, 2)
    }
}

struct MenuBarItemEditor: View {
    @Environment(MonitorStore.self) private var store
    @Binding var item: MenuBarItemConfig

    var body: some View {
        Form {
            Picker("항목", selection: $item.metric) {
                ForEach(MenuBarMetric.allCases.filter { $0 == item.metric || MenuBarMetric.available(on: store.info).contains($0) }) {
                    Text($0.title).tag($0)
                }
            }
            .onChange(of: item.metric) { _, metric in
                if !metric.supportedStyles.contains(item.style) { item.style = metric.defaultStyle }
            }
            if item.metric == .sensor {
                LabeledContent("센서") {
                    SensorMenu(title: item.sensorID.flatMap { store.sensor($0)?.name } ?? item.sensorName ?? String(localized: "선택…")) { sensor in
                        item.sensorID = sensor.id
                        item.sensorName = sensor.name
                    }
                    .fixedSize()
                }
            }
            Picker("형태", selection: $item.style) {
                ForEach(item.metric.supportedStyles) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("레이블", selection: $item.labelMode) {
                ForEach(MenuBarLabelMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if item.labelMode == .inline || item.labelMode == .stacked {
                TextField("레이블 텍스트", text: Binding(
                    get: { item.customLabel ?? "" },
                    set: { item.customLabel = $0.isEmpty ? nil : String($0.prefix(8)) }),
                          prompt: Text(item.metric == .sensor ? item.label : item.metric.defaultLabel))
            }
            Picker("색상", selection: $item.colorMode) {
                ForEach(MenuBarColorMode.allCases) { Text($0.title).tag($0) }
            }
            if item.style != .text {
                Toggle("값도 표시", isOn: $item.showValue)
            }
            if item.style == .graph {
                LabeledContent("그래프 너비") {
                    Slider(value: $item.graphWidth, in: 20...80, step: 2) { EmptyView() }
                }
            }
        }
    }
}

/// Live preview on simulated light and dark menu bars (pinned above the list).
struct MenuBarPreview: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MonitorStore.self) private var store

    var body: some View {
        let _ = store.tick
        let enabled = settings.menuBarItems.filter(\.isEnabled)
        VStack(spacing: 6) {
            ForEach([true, false], id: \.self) { dark in
                HStack(spacing: 8) {
                    Spacer()
                    if enabled.isEmpty {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .foregroundStyle(dark ? Color.white : Color.black)
                    } else if settings.menuBarMode == .combined {
                        Image(nsImage: render(enabled, dark: dark))
                    } else {
                        // Separate items stand 16 pt apart: the 8 pt the menu bar keeps on each side of an item.
                        HStack(spacing: 16) {
                            ForEach(enabled) { item in Image(nsImage: render([item], dark: dark)) }
                        }
                    }
                    Text("오전 9:41")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(dark ? Color.white : Color.black)
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(dark ? Color(white: 0.16) : Color(white: 0.92),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("메뉴 막대 미리보기")
    }

    /// One renderer for the preview, so its items keep their widths from tick to tick like the real ones.
    private static let renderer = MenuBarRenderer()

    private func render(_ enabled: [MenuBarItemConfig], dark: Bool) -> NSImage {
        let renderer = MenuBarPreview.renderer
        renderer.fontSize = settings.menuBarFontSize.valuePoints
        renderer.spacing = CGFloat(settings.menuBarSpacing)
        let image = renderer.image(for: enabled.map { ($0, MenuBarDataSource.data(for: $0, store: store)) }, dark: dark)
        let bitmap = rasterize(image, appearance: NSAppearance(named: dark ? .darkAqua : .aqua)!)
        // Template images are tinted by the menu bar; do the same here.
        return image.isTemplate ? bitmap.tinted(dark ? .white : .black) : bitmap
    }

    private func rasterize(_ image: NSImage, appearance: NSAppearance) -> NSImage {
        let scale: CGFloat = 2
        let size = image.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return image }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        appearance.performAsCurrentDrawingAppearance {
            image.draw(in: NSRect(origin: .zero, size: size))
        }
        NSGraphicsContext.restoreGraphicsState()
        let output = NSImage(size: size)
        output.addRepresentation(rep)
        return output
    }
}

struct HelperSettingsView: View {
    @Environment(MonitorStore.self) private var store
    @Environment(AppActions.self) private var actions

    var body: some View {
        Form {
            Section("상태") {
                LabeledContent("권한 헬퍼") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.helperConnected ? Color.green : Color(nsColor: .tertiaryLabelColor))
                            .frame(width: 7, height: 7)
                        Text(store.helperState.title)
                    }
                }
                if let detail = store.helperState.detail {
                    LabeledContent(store.helperConnected ? String(localized: "버전") : String(localized: "세부 정보"), value: detail)
                }
                LabeledContent("전력 데이터 출처", value: store.snapshot.power.source.label)
                LabeledContent("설치 위치", value: HelperInstaller.isInstalled ? HelperConstants.installedBinaryPath : String(localized: "설치 안 됨"))
                    .textSelection(.enabled)
                HStack {
                    Button(HelperInstaller.isInstalled ? String(localized: "재설치…") : String(localized: "헬퍼 설치…")) { actions.installHelper() }
                        .disabled(actions.helperBusy)
                    if HelperInstaller.isInstalled {
                        Button("제거…") { actions.uninstallHelper() }
                            .disabled(actions.helperBusy)
                    }
                    if actions.helperBusy { ProgressView().controlSize(.small) }
                    Spacer()
                }
                if let message = actions.helperMessage {
                    Text(message).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 300)
    }
}
