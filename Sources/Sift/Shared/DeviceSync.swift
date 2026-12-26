import Foundation
import Photos
import SiftCore

/// Shares your choices with Sift on your other devices, through a folder named Sift in your iCloud Drive. Each device
/// writes one small file there and reads the others'. Only choices and iCloud's names for photos are in it, never photos.
@MainActor
@Observable
final class DeviceSync {
    nonisolated static let folderName = "Sift"

    private(set) var isOn: Bool
    private(set) var lastSynced: Date?
    /// The other devices whose choices were found, e.g. "Mac".
    private(set) var others: [String] = []
    private(set) var problem: String?

    /// Layout tests on made-up pictures can share choices through a folder of their own.
    nonisolated static let testFolder = DemoLibrary.isOn
        ? ProcessInfo.processInfo.environment["SIFT_SYNC_FOLDER"].map { URL(fileURLWithPath: $0, isDirectory: true) } : nil
    /// While testing the layout, your own choices are never shared or changed.
    nonisolated static let isAllowed = !PhotoLibrary.isReadOnly || testFolder != nil

    nonisolated static var deviceName: String {
        #if os(macOS)
        "Mac"
        #else
        "iPhone"
        #endif
    }

    private static let onKey = "syncChoices", folderKey = "syncFolder"
    @ObservationIgnored private var written: ChoiceBook?

    init() {
        isOn = Self.testFolder != nil || (Self.isAllowed && UserDefaults.standard.bool(forKey: Self.onKey))
    }

    var lastSyncedText: String {
        guard let lastSynced else { return problem == nil ? "Syncing…" : "Not yet" }
        return lastSynced.timeIntervalSinceNow > -60 ? "Just now" : lastSynced.formatted(.relative(presentation: .named))
    }

    func turn(on: Bool) {
        isOn = on
        problem = nil; written = nil
        if !on { lastSynced = nil; others = [] }
        if Self.isAllowed, Self.testFolder == nil { UserDefaults.standard.set(on, forKey: Self.onKey) }
    }

    /// Remembers the folder you chose on this iPhone. Returns what's wrong with it, if anything.
    func use(folder picked: URL) -> String? {
        let access = picked.startAccessingSecurityScopedResource()
        defer { if access { picked.stopAccessingSecurityScopedResource() } }
        var folder = picked
        if picked.lastPathComponent != Self.folderName {
            // Chose iCloud Drive itself: use the Sift folder inside it.
            folder = picked.appendingPathComponent(Self.folderName, isDirectory: true)
            guard (try? folder.checkResourceIsReachable()) == true else {
                return "That isn't the Sift folder. Turn on syncing in Sift on your Mac first, then choose the folder named Sift in iCloud Drive."
            }
        }
        guard let bookmark = try? folder.bookmarkData() else { return "Sift couldn't open that folder." }
        if Self.isAllowed { UserDefaults.standard.set(bookmark, forKey: Self.folderKey) }
        turn(on: true)
        return nil
    }

    func succeeded(others: [String]) {
        guard isOn else { return }
        lastSynced = .now; problem = nil
        if self.others != others { self.others = others }
    }

    func failed(_ error: Error) {
        guard isOn else { return }
        problem = (error as? Failure)?.message ?? "Sift couldn't open its folder in iCloud Drive. It will keep trying."
    }

    enum Failure: Error {
        case noDrive, noFolder
        var message: String {
            switch self {
            case .noDrive: "iCloud Drive is off on this \(DeviceSync.deviceName). Turn it on in System Settings, then try again."
            case .noFolder: "The Sift folder in iCloud Drive can't be found. Choose it again."
            }
        }
    }

    // MARK: Files

    private nonisolated static let queue = DispatchQueue(label: "Sift.sync", qos: .utility)

    /// Saves this device's choices if they changed, and returns the other devices'.
    func exchange(_ mine: ChoiceBook) async throws -> [ChoiceBook] {
        let isNew = written != mine
        let books: [ChoiceBook] = try await withCheckedThrowingContinuation { done in
            Self.queue.async { done.resume(with: Result { try Self.exchange(mine, write: isNew) }) }
        }
        written = mine
        return books
    }

    private nonisolated static func exchange(_ mine: ChoiceBook, write: Bool) throws -> [ChoiceBook] {
        let folder = try openFolder()
        defer { folder.stopAccessingSecurityScopedResource() }
        let files = FileManager.default
        let own = folder.appendingPathComponent("Choices from \(mine.name) \(mine.device.prefix(8)).json")
        if write || !files.fileExists(atPath: own.path) {
            if read(own) != mine { try save(mine, to: own) }
        }
        return try files.contentsOfDirectory(atPath: folder.path).compactMap { name in
            // A file that isn't on this device yet can show up as ".Name.json.icloud".
            var name = name
            if name.hasPrefix("."), name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(7)) }
            guard name.hasPrefix("Choices from "), name.hasSuffix(".json"), name != own.lastPathComponent else { return nil }
            let url = folder.appendingPathComponent(name)
            waitForDownload(url)
            guard let book = read(url), book.device != mine.device else { return nil }
            return book
        }
    }

    private nonisolated static func openFolder() throws -> URL {
        let files = FileManager.default
        if let testFolder { return testFolder }
        guard isAllowed else { throw Failure.noFolder }
        #if os(macOS)
        let drive = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        guard files.fileExists(atPath: drive.path) else { throw Failure.noDrive }
        let folder = drive.appendingPathComponent(folderName, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
        #else
        var stale = false
        guard let bookmark = UserDefaults.standard.data(forKey: folderKey),
              let folder = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale) else { throw Failure.noFolder }
        _ = folder.startAccessingSecurityScopedResource()
        guard files.fileExists(atPath: folder.path) else { folder.stopAccessingSecurityScopedResource(); throw Failure.noFolder }
        if stale, let fresh = try? folder.bookmarkData() { UserDefaults.standard.set(fresh, forKey: folderKey) }
        return folder
        #endif
    }

    /// Gives iCloud up to ten seconds to bring the newest version. If it takes longer, the next round picks it up.
    private nonisolated static func waitForDownload(_ url: URL) {
        for _ in 0..<20 {
            var fresh = url
            fresh.removeAllCachedResourceValues()
            guard let status = try? fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
                  status != .current else { return }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    private nonisolated static func read(_ url: URL) -> ChoiceBook? {
        let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        guard status != .notDownloaded, FileManager.default.fileExists(atPath: url.path) else { return nil }
        var book: ChoiceBook?, problem: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { url in
            book = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ChoiceBook.self, from: $0) }
        }
        return book
    }

    private nonisolated static func save(_ book: ChoiceBook, to url: URL) throws {
        let data = try JSONEncoder().encode(book)
        var problem: NSError?, failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &problem) { url in
            do { try data.write(to: url, options: .atomic) } catch { failure = error }
        }
        if let error = failure ?? problem { throw error }
    }
}

extension PhotoLibrary {
    /// iCloud's names for photos, the same on all your devices. Photos that aren't in iCloud Photos have none.
    nonisolated static func cloudNames(for ids: [String]) -> [String: String] {
        if DemoLibrary.isOn { return Dictionary(uniqueKeysWithValues: ids.map { ($0, "cloud-" + $0) }) }
        var names: [String: String] = [:]
        for start in stride(from: 0, to: ids.count, by: 1000) {
            for (id, result) in PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: Array(ids[start..<min(start + 1000, ids.count)])) {
                if case .success(let cloud) = result { names[id] = cloud.archivalStringValue }
            }
        }
        return names
    }

    /// The photos here that go by these iCloud names. Only photos iCloud itself keeps the same on both devices. Photos can
    /// also match by what a picture looks like, but with duplicates that could be the wrong copy.
    nonisolated static func photos(named clouds: [String]) -> [String: String] {
        if DemoLibrary.isOn { return Dictionary(uniqueKeysWithValues: clouds.map { ($0, String($0.dropFirst(6))) }) }
        var found: [String: String] = [:]
        for start in stride(from: 0, to: clouds.count, by: 1000) {
            let chunk = clouds[start..<min(start + 1000, clouds.count)].compactMap(PHCloudIdentifier.init(archivalStringValue:))
            for (cloud, result) in PHPhotoLibrary.shared().localIdentifierMappings(forSynced: chunk) {
                if case .success(let id) = result { found[cloud.archivalStringValue] = id }
            }
        }
        return found
    }
}
