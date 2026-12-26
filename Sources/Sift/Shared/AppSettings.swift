import Foundation
import SiftCore

enum MatchingPreset: String, Codable, CaseIterable, Identifiable {
    case strict, normal, loose
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var options: GroupingOptions {
        switch self { case .strict: return .strict; case .normal: return .normal; case .loose: return .loose }
    }
    var explanation: String {
        switch self {
        case .strict: return "Only near-identical copies. Fewest false matches."
        case .normal: return "Catches re-compressed and resized copies (like Google Photos downloads)."
        case .loose: return "Also catches heavily compressed copies. Review groups before deleting."
        }
    }
}

struct AppSettings: Codable, Equatable {
    var sensitivity: [String: Double] = [
        JunkKind.dark.rawValue: 0.4, JunkKind.blurry.rawValue: 0.4,
        JunkKind.blank.rawValue: 0.4, JunkKind.lowQuality.rawValue: 0.3,
    ]
    var matching: MatchingPreset = .normal
    var findSimilar = true
    var allowNetwork = true
    var includeHidden = false
    var protectFavorites = true
    #if os(iOS)
    var concurrency = 4
    #else
    var concurrency = 6
    #endif
    var thumbnailSize: Double = 150
    /// Optional so settings saved by older versions still load.
    var keepRuleRaw: KeepRule?
    var keepRule: KeepRule {
        get { keepRuleRaw ?? .original }
        set { keepRuleRaw = newValue }
    }

    /// Suggest more than one photo to keep from a long series.
    var severalBestRaw: Bool?
    var severalBest: Bool {
        get { severalBestRaw ?? true }
        set { severalBestRaw = newValue }
    }

    func sensitivity(for kind: JunkKind) -> Double { sensitivity[kind.rawValue] ?? 0.4 }

    var groupingOptions: GroupingOptions {
        var o = matching.options
        o.findSimilar = findSimilar
        return o
    }

    private static let key = "settings-v1"
    static func load() -> AppSettings {
        if DemoLibrary.isOn { return AppSettings() }
        // Settings saved while the app was called "Still" live under its old app ID.
        let legacy = UserDefaults(suiteName: "app.still.photocleaner")?.data(forKey: key)
        guard let data = UserDefaults.standard.data(forKey: key) ?? legacy,
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }
    func save() {
        guard !PhotoLibrary.isReadOnly else { return }
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

/// Review decisions that survive relaunches.
struct SavedState: Codable {
    var marked: Set<String> = []
    var dismissedJunk: Set<String> = []
    var dismissedClusters: Set<String> = []
    var lastScan: Date?
    /// Duplicate group id -> the copy you chose to keep. Optional so older state files still load.
    var keeperOverrides: [String: String]?
    /// Group id -> the photos you chose to keep. Replaces `keeperOverrides`.
    var pickOverrides: [String: [String]]?
    /// When each choice was made on this device, for sharing with your other devices.
    var book: ChoiceBook?
    /// Marked photo -> the other device it was marked on.
    var markedBy: [String: String]?
    /// iCloud's names for the photos in `book`, also for ones that have been deleted since.
    var cloudNames: [String: String]?
    /// The latest known choices of your other devices, by iCloud's names for photos.
    var others: [String: ChoiceBook]?

    static var url: URL {
        let base = SupportFolder.url
        return base.appendingPathComponent("state.json")
    }
    static func load() -> SavedState {
        guard let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(SavedState.self, from: data) else { return SavedState() }
        return s
    }
}

/// ~/Library/Application Support/Sift. On first launch after the rename from "Still", the old folder
/// (scan cache, marks, kept-copy choices) is moved here so nothing has to be scanned again.
enum SupportFolder {
    static let url: URL = {
        let fm = FileManager.default
        if DemoLibrary.isOn {
            let own = fm.temporaryDirectory.appendingPathComponent(DeviceSync.testFolder == nil ? "Sift Demo" : "Sift Demo Sync", isDirectory: true)
            try? fm.createDirectory(at: own, withIntermediateDirectories: true)
            return own
        }
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let current = support.appendingPathComponent("Sift", isDirectory: true)
        let legacy = support.appendingPathComponent("Still", isDirectory: true)
        if !fm.fileExists(atPath: current.path), fm.fileExists(atPath: legacy.path) {
            try? fm.moveItem(at: legacy, to: current)
        }
        try? fm.createDirectory(at: current, withIntermediateDirectories: true)
        return current
    }()
}
