import Foundation
import Observation

/// The app's display language. A choice other than the system's is stored as the app's own AppleLanguages, which
/// macOS reads at launch (the same setting as System Settings › Language & Region › Applications).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, ko, en, ja
    var id: String { rawValue }
    /// Languages are named in their own language, so each stays recognizable whatever the current one is.
    var title: String {
        switch self {
        case .system: return String(localized: "시스템 언어")
        case .ko: return "한국어"
        case .en: return "English"
        case .ja: return "日本語"
        }
    }

    /// The language the app runs in now.
    static var current: AppLanguage {
        let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        guard let first = (domain["AppleLanguages"] as? [String])?.first else { return .system }
        return AppLanguage.allCases.first { $0 != .system && first.hasPrefix($0.rawValue) } ?? .system
    }
}

enum MenuBarMode: String, CaseIterable, Codable, Identifiable {
    case combined, separate
    var id: String { rawValue }
    var title: String { self == .combined ? String(localized: "하나로 합치기") : String(localized: "항목별로 분리") }
}

enum MenuBarClickAction: String, CaseIterable, Codable, Identifiable {
    case popover, mainWindow
    var id: String { rawValue }
    var title: String { self == .popover ? String(localized: "요약 팝오버 열기") : String(localized: "메인 창 열기") }
}

enum MenuBarFontSize: String, CaseIterable, Codable, Identifiable {
    case small, regular, large
    var id: String { rawValue }
    var title: String {
        switch self {
        case .small: return String(localized: "작게")
        case .regular: return String(localized: "보통")
        case .large: return String(localized: "크게")
        }
    }
    var valuePoints: CGFloat {
        switch self {
        case .small: return 11
        case .regular: return 12
        case .large: return 13
        }
    }
}

@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var updateInterval: Double { didSet { save("updateInterval", updateInterval) } }
    var temperatureUnit: TemperatureUnit {
        didSet {
            Fmt.temperatureUnit = temperatureUnit
            save("temperatureUnit", temperatureUnit.rawValue)
        }
    }
    /// Menu bar only while no window is open: the Dock icon and the app switcher entry come and go with the windows.
    var hideFromDock: Bool { didSet { save("hideFromDock", hideFromDock) } }
    var showMainWindowAtLaunch: Bool { didSet { save("showMainWindowAtLaunch", showMainWindowAtLaunch) } }
    var menuBarItems: [MenuBarItemConfig] { didSet { saveItems() } }
    /// The running train: its own menu bar item.
    var train: TrainSettings {
        didSet { if let data = try? JSONEncoder().encode(train) { defaults.set(data, forKey: "train") } }
    }
    var menuBarMode: MenuBarMode { didSet { save("menuBarMode", menuBarMode.rawValue) } }
    var menuBarFontSize: MenuBarFontSize { didSet { save("menuBarFontSize", menuBarFontSize.rawValue) } }
    var menuBarClickAction: MenuBarClickAction { didSet { save("menuBarClickAction", menuBarClickAction.rawValue) } }
    var menuBarSpacing: Double { didSet { save("menuBarSpacing", menuBarSpacing) } }
    var showHIDSensors: Bool { didSet { save("showHIDSensors", showHIDSensors) } }
    var helperPromptSuppressed: Bool { didSet { save("helperPromptSuppressed", helperPromptSuppressed) } }
    var chartWindow: Double { didSet { save("chartWindow", chartWindow) } }
    /// Takes effect at the next launch.
    var appLanguage: AppLanguage {
        didSet {
            if appLanguage == .system {
                defaults.removeObject(forKey: "AppleLanguages")
            } else {
                defaults.set([appLanguage.rawValue], forKey: "AppleLanguages")
            }
        }
    }

    init() {
        let d = UserDefaults.standard
        updateInterval = d.object(forKey: "updateInterval") as? Double ?? 1.0
        temperatureUnit = TemperatureUnit(rawValue: d.string(forKey: "temperatureUnit") ?? "") ?? .celsius
        // Earlier versions stored a three-way Dock icon mode; "never" is the same as hiding the icon.
        hideFromDock = d.object(forKey: "hideFromDock") as? Bool ?? (d.string(forKey: "dockIconMode") == "never")
        showMainWindowAtLaunch = d.object(forKey: "showMainWindowAtLaunch") as? Bool ?? true
        menuBarMode = MenuBarMode(rawValue: d.string(forKey: "menuBarMode") ?? "") ?? .combined
        menuBarFontSize = MenuBarFontSize(rawValue: d.string(forKey: "menuBarFontSize") ?? "") ?? .regular
        menuBarClickAction = MenuBarClickAction(rawValue: d.string(forKey: "menuBarClickAction") ?? "") ?? .popover
        menuBarSpacing = min(16, max(0, d.object(forKey: "menuBarSpacing") as? Double ?? 6))
        showHIDSensors = d.object(forKey: "showHIDSensors") as? Bool ?? true
        helperPromptSuppressed = d.object(forKey: "helperPromptSuppressed") as? Bool ?? false
        chartWindow = d.object(forKey: "chartWindow") as? Double ?? 300
        appLanguage = AppLanguage.current
        train = d.data(forKey: "train").flatMap { try? JSONDecoder().decode(TrainSettings.self, from: $0) } ?? TrainSettings()
        if let data = d.data(forKey: "menuBarItems"), let items = try? JSONDecoder().decode([MenuBarItemConfig].self, from: data) {
            menuBarItems = items
        } else {
            menuBarItems = MenuBarItemConfig.defaults
        }
        Fmt.temperatureUnit = temperatureUnit
    }

    private func save(_ key: String, _ value: Any) { defaults.set(value, forKey: key) }

    private func saveItems() {
        if let data = try? JSONEncoder().encode(menuBarItems) { defaults.set(data, forKey: "menuBarItems") }
    }
}
