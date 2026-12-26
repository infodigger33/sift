import UniformTypeIdentifiers
import SwiftUI
import Photos
import Observation
import SiftCore

enum SidebarItem: Hashable {
    case overview, quickSift, duplicates, videoDuplicates, similar, junk(JunkKind), screenshots, utility, marked
}

enum ScanPhase: Equatable {
    case idle, loading, analyzing, grouping
}

struct ScanProgress {
    var done = 0
    var total = 0
    var failed = 0
    /// What is being done, e.g. "Analyzing".
    var step = "Analyzing"
    var startedAt = Date()
    var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
    var remaining: TimeInterval? {
        let elapsed = Date().timeIntervalSince(startedAt)
        guard done >= 30, elapsed > 5 else { return nil }
        return elapsed / Double(done) * Double(total - done)
    }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var isError = false
}

@MainActor
@Observable
final class AppModel {
    // MARK: Published state
    var authorization: PHAuthorizationStatus = PhotoLibrary.shared.authorization
    var phase: ScanPhase = .idle
    var progress = ScanProgress()
    var selection: SidebarItem? = .overview
    var toast: Toast?
    var isWorking = false   // deleting / adding to album

    var settings = AppSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            if settings.sensitivity != oldValue.sensitivity || settings.protectFavorites != oldValue.protectFavorites { rebuildJunk() }
            if settings.matching != oldValue.matching || settings.findSimilar != oldValue.findSimilar { Task { await regroup() } }
            if settings.keepRule != oldValue.keepRule || settings.severalBest != oldValue.severalBest { recomputeKeepers() }
        }
    }

    /// Number of photos in the library / analysed so far / still waiting.
    private(set) var libraryCount = 0
    private(set) var analyzedCount = 0
    private(set) var pendingCount = 0
    /// Photos scanned by an older version of Sift that the next scan will take a second, quick look at.
    private(set) var upgradeCount = 0
    private(set) var lastScan: Date?

    private(set) var duplicates: [PhotoCluster] = []
    private(set) var similar: [PhotoCluster] = []
    private(set) var videoDuplicates: [PhotoCluster] = []
    private(set) var videoCount = 0
    /// Cluster id -> the photos to keep, best first. Copies always have one, a series can have several.
    private(set) var picks: [String: [SeriesPick]] = [:]
    /// Cluster id -> the photos you chose to keep.
    private(set) var pickOverrides: [String: [String]] = [:]
    private(set) var junk: [JunkKind: [String]] = [:]         // worst first
    private(set) var screenshots: [String] = []               // newest first
    private(set) var utility: [String] = []

    private(set) var marked: Set<String> = [] { didSet { markedBytes = bytes(of: marked) } }
    private(set) var markedBytes: Int64 = 0
    private(set) var dismissedJunk: Set<String> = []
    private(set) var dismissedClusters: Set<String> = []

    // MARK: Storage (not observed directly by views)
    @ObservationIgnored private(set) var items: [String: PhotoItem] = [:]
    @ObservationIgnored private(set) var assets: [String: PHAsset] = [:]
    @ObservationIgnored private(set) var records: [String: AnalysisRecord] = [:]
    @ObservationIgnored private(set) var scores: [String: JunkScores] = [:]
    @ObservationIgnored private(set) var shots: [String: ShotQuality] = [:]
    @ObservationIgnored private var checks: [PairCandidate: PairDifference] = [:]
    /// Possible copies the next scan compares up close.
    @ObservationIgnored private var unchecked: [PairCandidate] = []
    /// Feature prints of photos in a series, to tell different moments apart.
    @ObservationIgnored private var seriesPrints: [String: [Float]] = [:]
    @ObservationIgnored private let store = AnalysisStore()
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var loaded = false

    // MARK: Sharing choices with your other devices
    let sync = DeviceSync()
    /// True while you're being asked whether to delete, so what you agree to can't change under you.
    @ObservationIgnored var isConfirming = false
    /// Marked photo -> the other device it was marked on.
    private(set) var markedBy: [String: String] = [:]
    /// The latest known choices of each other device, by iCloud's names for photos. Kept, so nothing changes back when
    /// iCloud can't be reached.
    @ObservationIgnored private var others: [String: ChoiceBook] = [:]
    /// Every choice made on this device.
    @ObservationIgnored private var book: ChoiceBook
    /// The choices as last written down in `book`, to see what changed.
    @ObservationIgnored private var noted: Choices
    @ObservationIgnored private var notedBook: ChoiceBook
    /// The latest choice known from any device. New ones always come after it, even if a clock is off.
    @ObservationIgnored private var latestSeen = Date.distantPast
    @ObservationIgnored private var cloudNames: [String: String] = [:]
    @ObservationIgnored private var cloudPhotos: [String: String] = [:]
    /// Photos already looked up. Done again when the library is read again.
    @ObservationIgnored private var named: Set<String> = []
    @ObservationIgnored private var unknownNames: Set<String> = []
    @ObservationIgnored private var adopted: [ChoiceBook] = []
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var syncSoon: Task<Void, Never>?

    private struct Choices {
        var marked: Set<String>, junk: Set<String>, clusters: Set<String>, picks: [String: [String]]
    }

    init() {
        let saved = SavedState.load()
        marked = saved.marked
        dismissedJunk = saved.dismissedJunk
        dismissedClusters = saved.dismissedClusters
        lastScan = saved.lastScan
        markedBy = saved.markedBy ?? [:]
        others = saved.others ?? [:]
        cloudNames = saved.cloudNames ?? [:]
        let picks = (saved.keeperOverrides ?? [:]).mapValues { [$0] }.merging(saved.pickOverrides ?? [:]) { _, new in new }
        noted = Choices(marked: saved.marked, junk: saved.dismissedJunk, clusters: saved.dismissedClusters, picks: picks)
        book = saved.book ?? Self.firstBook(saved, picks)
        notedBook = book
        pickOverrides = picks
        latestSeen = book.latest ?? .distantPast
    }

    /// Choices from before Sift kept track of when they were made: any later one counts more.
    private static func firstBook(_ saved: SavedState, _ picks: [String: [String]]) -> ChoiceBook {
        let old = Date(timeIntervalSinceReferenceDate: 0)
        var book = ChoiceBook(device: UUID().uuidString, name: DeviceSync.deviceName)
        for id in saved.marked { book.marks[id] = Dated(true, old) }
        for id in saved.dismissedJunk { book.notJunk[id] = old }
        for id in saved.dismissedClusters { if let key = GroupKey(clusterID: id) { book.notDuplicates[key] = old } }
        for (id, keep) in picks { if let key = GroupKey(clusterID: id) { book.keeps[key] = Dated(keep, old) } }
        return book
    }

    var isAuthorized: Bool { authorization == .authorized || authorization == .limited }
    /// True from tapping Scan until the scan (including grouping afterwards) is over.
    var isScanning: Bool { scanTask != nil }
    var isBusy: Bool { phase != .idle }

    // MARK: - Startup

    func start() async {
        authorization = PhotoLibrary.shared.authorization
        if isAuthorized && !loaded { await loadLibrary() }
    }

    func connect() async {
        authorization = await PhotoLibrary.shared.requestAuthorization()
        if isAuthorized { await loadLibrary() }
    }

    /// Reads the library list and cached analysis, then builds results from what is already known.
    func loadLibrary() async {
        guard phase == .idle else { return }
        phase = .loading
        let includeHidden = settings.includeHidden
        let store = self.store
        let (items, assets, cached, shots, checks) = await Task.detached(priority: .userInitiated) {
            let fetched = PhotoLibrary.shared.fetchPhotos(includeHidden: includeHidden)
            var items: [String: PhotoItem] = [:], assets: [String: PHAsset] = [:]
            items.reserveCapacity(fetched.count); assets.reserveCapacity(fetched.count)
            for a in fetched {
                items[a.localIdentifier] = PhotoItem(asset: a)
                assets[a.localIdentifier] = a
            }
            let signatures = items.mapValues(\.signature)
            return (items, assets, store.loadRecords(), store.loadShots(signatures), store.loadChecks(signatures))
        }.value
        self.items = items
        self.assets = assets
        self.shots = shots
        self.checks = checks
        // Keep only cache entries that still match their photo.
        records = cached.filter { items[$0.key]?.signature == $0.value.signature }
        scores = records.mapValues { Self.score($0, shots[$0.id]) }
        // Forget decisions about photos that no longer exist.
        marked.formIntersection(items.keys)
        named = []; unknownNames = []; adopted = []
        loaded = true
        updateCounts()
        rebuildJunk()
        phase = .idle
        await regroup()
        Task { await syncNow() }
    }

    private func updateCounts() {
        libraryCount = items.count
        videoCount = items.values.reduce(0) { $0 + ($1.isVideo ? 1 : 0) }
        analyzedCount = records.count
        pendingCount = max(0, items.count - records.count)
        // A handful that can't be loaded isn't worth asking for another scan.
        let old = records.values.reduce(0) { $0 + (needsBlur($1) ? 1 : 0) }
        upgradeCount = old * 100 > records.count ? old : 0
    }

    private static func score(_ r: AnalysisRecord, _ shot: ShotQuality?) -> JunkScores {
        JunkClassifier.scores(r.metrics, aesthetics: r.aesthetics, blur: r.blur, subject: shot?.subject)
    }

    /// Blur only matters for camera photos.
    private func needsBlur(_ r: AnalysisRecord) -> Bool {
        guard r.blur == nil, let item = items[r.id] else { return false }
        return !item.isVideo && !item.isScreenshotSubtype && min(item.width, item.height) >= 100
    }

    // MARK: - Scanning

    func scan() {
        guard isAuthorized, scanTask == nil else { return }
        scanTask = Task { [weak self] in
            await self?.runScan()
            self?.scanTask = nil
        }
    }

    func stopScan() { scanTask?.cancel() }

    private func runScan() async {
        await loadLibrary()
        let todo = items.values.filter { records[$0.id] == nil }
            .sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
            .compactMap { item in assets[item.id].map { (item, $0) } }
        let allowNetwork = settings.allowNetwork
        let store = self.store
        // Loading a preview is mostly waiting, analyzing it is work for the Neural Engine. So load well ahead, but only
        // analyze as many at once as the chip can handle.
        let gate = Gate(max(1, min(12, settings.concurrency)))
        var pendingSave: [(record: AnalysisRecord, thumb: [UInt8], print: [Float]?)] = []
        let result = await work("Analyzing", todo) { item, asset in
            await Self.analyze(item: item, asset: asset, allowNetwork: allowNetwork, gate: gate)
        } each: { _, result in
            let (record, thumb, print) = result
            records[record.id] = record
            scores[record.id] = Self.score(record, shots[record.id])
            pendingSave.append((record, thumb, print))
            if pendingSave.count >= 200 {
                let batch = pendingSave; pendingSave.removeAll(keepingCapacity: true)
                Task.detached(priority: .utility) { store.save(batch) }
            }
        }
        let batch = pendingSave
        await Task.detached(priority: .userInitiated) { store.save(batch) }.value

        var compared = 0
        if !Task.isCancelled { await measureBlur(allowNetwork) }
        updateCounts()
        rebuildJunk()
        if !Task.isCancelled {
            // Group first, so only photos in a group get the slower second look.
            phase = .idle
            if !todo.isEmpty { await regroup() }
            compared = await compareCopies(allowNetwork)
            await studyShots(allowNetwork, gate: gate)
            rebuildJunk()
        }
        let cancelled = Task.isCancelled
        phase = .idle
        if !cancelled { lastScan = Date(); saveState() }
        // Close-up comparisons change the groups; a look at faces only changes which photos to keep.
        if compared > 0 || (cancelled && !todo.isEmpty) { await regroup() } else { recomputeKeepers() }
        if cancelled {
            showToast("Scan paused. Everything so far is saved. Scan again to continue where you left off.")
        } else if result.failed > 0 {
            showToast("Scan finished. \(count(result.failed, "item")) could not be loaded (often iCloud downloads). Scan again to retry.")
        } else if todo.isEmpty {
            showToast("Everything is up to date. \(count(libraryCount, "item")) checked.")
        } else {
            showToast("Scan finished. \(count(result.done, "new item")) analyzed.")
        }
    }

    /// Runs `job` for every photo, several at once, and hands results back in turn. Shows progress under `step`.
    private func work<R: Sendable>(_ step: String, _ todo: [(PhotoItem, PHAsset)], showing: Bool = true,
                                   _ job: @escaping @Sendable (PhotoItem, PHAsset) async -> R?,
                                   each: (String, R) -> Void) async -> (done: Int, failed: Int) {
        guard !todo.isEmpty, !Task.isCancelled else { return (0, 0) }
        phase = .analyzing
        progress = ScanProgress(total: todo.count, step: step)
        var done = 0, failed = 0, lastUpdate = Date()
        await withTaskGroup(of: (String, R?).self) { group in
            var iterator = todo.makeIterator()
            func addNext() {
                guard let (item, asset) = iterator.next() else { return }
                group.addTask { (item.id, Task.isCancelled ? nil : await job(item, asset)) }
            }
            for _ in 0..<max(4, settings.concurrency * 3) { addNext() }
            for await (id, result) in group {
                if Task.isCancelled { group.cancelAll(); break }
                done += 1
                if let result { each(id, result) } else { failed += 1 }
                if Date().timeIntervalSince(lastUpdate) > 0.3 {
                    lastUpdate = Date()
                    progress.done = done; progress.failed = failed
                    analyzedCount = records.count
                    pendingCount = max(0, items.count - records.count)
                }
                addNext()
            }
        }
        progress.done = done; progress.failed = failed
        return (done, failed)
    }

    private func pairs(_ ids: some Sequence<String>) -> [(PhotoItem, PHAsset)] {
        ids.compactMap { id in items[id].flatMap { i in assets[id].map { (i, $0) } } }
    }

    /// Adds the blur measurement to photos scanned by an older version. Quick: no Vision needed.
    private func measureBlur(_ allowNetwork: Bool) async {
        let store = self.store
        var save: [(id: String, blur: BlurMeasure)] = []
        _ = await work("Checking for blur", pairs(records.values.filter(needsBlur).map(\.id))) { _, asset -> BlurMeasure? in
            await PhotoLibrary.shared.analysisImage(for: asset, allowNetwork: allowNetwork).flatMap(BlurEstimator.measure)
        } each: { id, blur in
            records[id]?.blur = blur
            if let r = records[id] { scores[id] = Self.score(r, shots[id]) }
            save.append((id, blur))
            if save.count >= 2000 {
                let batch = save; save.removeAll(keepingCapacity: true)
                Task.detached(priority: .utility) { store.saveBlur(batch) }
            }
        }
        let batch = save
        await Task.detached { store.saveBlur(batch) }.value
    }

    /// Looks at possible copies side by side at a larger size.
    private func compareCopies(_ allowNetwork: Bool) async -> Int {
        let store = self.store, items = self.items, assets = self.assets
        // Keyed by the first photo so each pair is one job.
        let byPhoto = Dictionary(grouping: unchecked, by: \.a)
        var save: [(pair: PairCandidate, sigA: String, sigB: String, difference: PairDifference)] = [], compared = 0
        _ = await work("Comparing possible copies", pairs(byPhoto.keys)) { item, asset -> [(PairCandidate, PairDifference)]? in
            guard let first = await PhotoLibrary.shared.analysisImage(for: asset, side: CGFloat(PairCheck.side), allowNetwork: allowNetwork) else { return nil }
            var out: [(PairCandidate, PairDifference)] = []
            for pair in byPhoto[item.id] ?? [] where !Task.isCancelled {
                guard let other = assets[pair.b],
                      let second = await PhotoLibrary.shared.analysisImage(for: other, side: CGFloat(PairCheck.side), allowNetwork: allowNetwork),
                      let d = PairCheck.compare(first, second, quarterTurns: pair.turns) else { continue }
                out.append((pair, d))
            }
            return out
        } each: { _, found in
            compared += found.count
            for (pair, d) in found {
                checks[pair] = d
                if let a = items[pair.a], let b = items[pair.b] { save.append((pair, a.signature, b.signature, d)) }
            }
            if save.count >= 500 {
                let batch = save; save.removeAll(keepingCapacity: true)
                Task.detached(priority: .utility) { store.saveChecks(batch) }
            }
        }
        let batch = save
        await Task.detached { store.saveChecks(batch) }.value
        return compared
    }

    /// Looks at faces and detail in series, and for a subject in photos that look accidental.
    private func studyShots(_ allowNetwork: Bool, gate: Gate) async {
        let store = self.store
        let suspicious = Set(records.values.filter { r in
            guard let item = items[r.id], !item.isVideo, !isScreenshot(item, r) else { return false }
            return JunkClassifier.needsSubjectCheck(r.metrics, aesthetics: r.aesthetics, blur: r.blur)
        }.map(\.id))
        let series = Set(similar.flatMap(\.memberIDs))
        let todo = suspicious.union(series).filter { shots[$0] == nil || (suspicious.contains($0) && shots[$0]?.subject == nil) }
        var save: [(id: String, signature: String, quality: ShotQuality)] = []
        _ = await work("Looking for the best shots", pairs(todo)) { item, asset -> ShotQuality? in
            guard let image = await PhotoLibrary.shared.analysisImage(for: asset, side: CGFloat(ShotAnalyzer.side), allowNetwork: allowNetwork) else { return nil }
            return await gate.run { ShotAnalyzer.analyze(image, findSubject: suspicious.contains(item.id)) }
        } each: { id, quality in
            shots[id] = quality
            if let r = records[id] { scores[id] = Self.score(r, quality) }
            if let item = items[id] { save.append((id, item.signature, quality)) }
            if save.count >= 500 {
                let batch = save; save.removeAll(keepingCapacity: true)
                Task.detached(priority: .utility) { store.saveShots(batch) }
            }
        }
        let batch = save
        await Task.detached { store.saveShots(batch) }.value
    }

    nonisolated private static func analyze(item: PhotoItem, asset: PHAsset, allowNetwork: Bool, gate: Gate) async -> (AnalysisRecord, [UInt8], [Float]?)? {
        if Task.isCancelled { return nil }
        guard let image = await PhotoLibrary.shared.analysisImage(for: asset, allowNetwork: allowNetwork),
              let analysis = await gate.run({ ImageAnalyzer.analyze(image, rate: !item.isVideo && !item.isScreenshotSubtype) }) else { return nil }
        let info = PhotoLibrary.resourceInfo(for: asset)
        let record = AnalysisRecord(id: item.id, signature: item.signature, filename: info.filename, uti: info.uti,
                                    fileSize: info.size, metrics: analysis.metrics, aesthetics: analysis.aesthetics,
                                    isUtility: analysis.isUtility, blur: analysis.blur)
        return (record, analysis.thumbnail, analysis.featurePrint)
    }

    // MARK: - Results

    func regroup() async {
        guard phase == .idle, !records.isEmpty else { return }
        phase = .grouping
        let inputs: [(PhotoItem, AnalysisRecord)] = records.values.compactMap { r in items[r.id].map { ($0, r) } }
        let screenshotIDs = Set(inputs.filter { isScreenshot($0.0, $0.1) }.map(\.0.id))
        let options = settings.groupingOptions
        let store = self.store, checks = self.checks
        let result = await Task.detached(priority: .userInitiated) { () -> (photos: GroupingResult, videos: [PhotoCluster], prints: [String: [Float]]) in
            let extra = store.loadGroupingData()
            func groupingItem(_ item: PhotoItem, _ record: AnalysisRecord) -> GroupingItem {
                GroupingItem(id: item.id, created: item.created, width: item.width, height: item.height,
                             pHash: record.metrics.pHash, dHash: record.metrics.dHash,
                             featurePrint: extra[item.id]?.print, thumbnail: extra[item.id]?.thumb,
                             meanLuma: record.metrics.meanLuma, sharpness: record.metrics.sharpness,
                             isScreenshot: screenshotIDs.contains(item.id), format: record.uti,
                             duration: item.duration, contrast: record.metrics.lumaStdDev, name: record.filename)
            }
            let photos = inputs.filter { !$0.0.isVideo }.map(groupingItem)
            let videos = inputs.filter { $0.0.isVideo }.map(groupingItem)
            let photoResult = Grouper.group(photos, options: options, checks: checks)
            // Videos: duplicates only. "Similar" makes little sense from a single frame.
            var videoOptions = options
            videoOptions.findSimilar = false
            let videoResult = Grouper.cluster(videos, options: videoOptions)
            var prints: [String: [Float]] = [:]
            for id in photoResult.similar.lazy.flatMap(\.memberIDs) { prints[id] = extra[id]?.print }
            return (photoResult, videoResult.duplicates, prints)
        }.value
        unchecked = result.photos.unchecked
        seriesPrints = result.prints
        applyClusters(duplicates: result.photos.duplicates, similar: result.photos.similar, videos: result.videos)
        phase = .idle
    }

    private func applyClusters(duplicates: [PhotoCluster], similar: [PhotoCluster], videos: [PhotoCluster]) {
        let hidden = HiddenGroups(dismissedClusters.compactMap(GroupKey.init(clusterID:)))
        self.duplicates = duplicates.filter { !hidden.contains($0) }
            .sorted { (latestDate($0) ?? .distantPast) > (latestDate($1) ?? .distantPast) }
        self.videoDuplicates = videos.filter { !hidden.contains($0) }
            .sorted { (latestDate($0) ?? .distantPast) > (latestDate($1) ?? .distantPast) }
        self.similar = similar.filter { !hidden.contains($0) }
            .sorted { (latestDate($0) ?? .distantPast) > (latestDate($1) ?? .distantPast) }
        recomputeKeepers()
        spareOneOfEach()
    }

    /// Which duplicate group a photo belongs to, so a series doesn't keep two copies of one shot.
    @ObservationIgnored private var copyGroup: [String: Int] = [:]

    private func recomputeKeepers() {
        var picks: [String: [SeriesPick]] = [:]
        copyGroup = [:]
        for (n, c) in duplicates.enumerated() { for id in c.memberIDs { copyGroup[id] = n } }
        for c in duplicates + videoDuplicates + similar {
            let chosen = (pickOverrides[c.id] ?? []).filter(c.memberIDs.contains)
            if !chosen.isEmpty {
                picks[c.id] = chosen.map { SeriesPick(id: $0, reason: "you chose it") }
            } else if c.kind == .similar {
                picks[c.id] = SeriesRanker.picks(c.memberIDs.map { seriesShot($0, copyGroup[$0]) }, several: settings.severalBest)
            } else {
                let best = KeeperRanker.best(c.memberIDs.map(copyInfo), rule: settings.keepRule)
                picks[c.id] = [SeriesPick(id: best?.id ?? c.memberIDs[0], reason: best?.reason ?? Self.identicalReason)]
            }
        }
        self.picks = picks
        if ProcessInfo.processInfo.environment["SIFT_REPORT"] != nil, !duplicates.isEmpty { writeKeeperReport() }
    }

    private func seriesShot(_ id: String, _ copyGroup: Int?) -> SeriesShot {
        let item = items[id], r = records[id]
        return SeriesShot(id: id, created: item?.created, isFavorite: item?.isFavorite ?? false, isEdited: item?.hasAdjustments ?? false,
                          aesthetics: r?.aesthetics, blur: r?.blur, quality: shots[id], meanLuma: r?.metrics.meanLuma ?? 0.5,
                          brightFraction: r?.metrics.brightFraction ?? 0, featurePrint: seriesPrints[id], copyGroup: copyGroup)
    }

    /// Developer check: every duplicate group's pick and reason, plus where the old size-first rule disagreed.
    private func writeKeeperReport() {
        func describe(_ i: CopyInfo) -> String {
            var f = [i.format.isEmpty ? "?" : i.format, "\(i.pixelCount / 1000)k px", Format.bytes(i.fileSize)]
            if i.isLivePhoto { f.append("Live") }
            if i.hasLocation { f.append("loc") }
            if i.hasAdjustments { f.append("edited") }
            if i.isFavorite { f.append("fav") }
            f.append(i.created.map { Format.date.string(from: $0) } ?? "no date")
            f.append(i.filename)
            return f.joined(separator: " | ")
        }
        func oldPick(_ ids: [String]) -> String {
            ids.max { a, b in
                let x = copyInfo(a), y = copyInfo(b)
                if x.isFavorite != y.isFavorite { return !x.isFavorite }
                if x.pixelCount != y.pixelCount { return x.pixelCount < y.pixelCount }
                if x.hasAdjustments != y.hasAdjustments { return !x.hasAdjustments }
                if x.fileSize != y.fileSize { return x.fileSize < y.fileSize }
                if x.hasLocation != y.hasLocation { return !x.hasLocation }
                return (x.created ?? .distantFuture) > (y.created ?? .distantFuture)
            } ?? ids[0]
        }
        var lines: [String] = [], tally: [String: Int] = [:], changed = 0
        for c in duplicates {
            let keep = picks[c.id]?.first?.id ?? ""
            let reason = picks[c.id]?.first?.reason ?? ""
            tally[reason, default: 0] += 1
            let old = oldPick(c.memberIDs)
            if old != keep { changed += 1 }
            lines.append("GROUP \(c.memberIDs.count) copies — keep because \(reason)\(old != keep ? "   [OLD RULE PICKED DIFFERENTLY]" : "")")
            for id in c.memberIDs {
                lines.append("  \(id == keep ? "KEEP" : "    ") \(describe(copyInfo(id)))")
            }
        }
        let header = ["\(duplicates.count) groups, \(changed) where the old rule picked a different copy", "Reasons:"]
            + tally.sorted { $0.value > $1.value }.map { "  \($0.value)  \($0.key)" } + [""]
        let url = SavedState.url.deletingLastPathComponent().appendingPathComponent("keeper-report.txt")
        try? (header + lines).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static let identicalReason = "identical"

    /// The photos to keep in a group, best first.
    func keepers(in cluster: PhotoCluster) -> [String] { picks[cluster.id]?.map(\.id) ?? [] }

    func isKeeperOverridden(_ cluster: PhotoCluster) -> Bool {
        pickOverrides[cluster.id]?.contains(where: cluster.memberIDs.contains) ?? false
    }

    /// Keep this copy instead of Sift's suggestion. It is unmarked if it was marked.
    func setKeeper(_ id: String, in cluster: PhotoCluster) { setKeepers([id], in: cluster) }

    /// Adds a photo of a series to the ones to keep, or drops it. One always stays.
    func toggleKeeper(_ id: String, in cluster: PhotoCluster) {
        var now = keepers(in: cluster)
        if let i = now.firstIndex(of: id) {
            guard now.count > 1 else { return }
            now.remove(at: i)
        } else { now.append(id) }
        setKeepers(now, in: cluster)
    }

    private func setKeepers(_ ids: [String], in cluster: PhotoCluster) {
        pickOverrides[cluster.id] = ids
        marked.subtract(ids)
        recomputeKeepers()
        saveState(kept: ids)
    }

    func resetKeeper(in cluster: PhotoCluster) {
        pickOverrides[cluster.id] = nil
        recomputeKeepers()
        saveState()
    }

    /// Settles a group in one step: keeps these photos and marks the rest (protected favorites stay unmarked).
    /// Nothing is deleted. The result puts everything back when passed to `undo`.
    func settle(_ cluster: PhotoCluster, keeping ids: [String]) -> GroupChoice {
        let before = GroupChoice(cluster: cluster, marked: marked.intersection(cluster.memberIDs),
                                 override: pickOverrides[cluster.id], picks: picks[cluster.id])
        let keep = ids.filter(cluster.memberIDs.contains)
        guard !keep.isEmpty else { return before }   // never mark a whole group
        if Set(keep) != Set(keepers(in: cluster)) {
            pickOverrides[cluster.id] = keep
            picks[cluster.id] = keep.map { SeriesPick(id: $0, reason: "you chose it") }
        }
        marked.subtract(keep)
        markExtras(in: [cluster])
        return before
    }

    func undo(_ choice: GroupChoice) {
        pickOverrides[choice.cluster.id] = choice.override
        picks[choice.cluster.id] = choice.picks
        marked = marked.subtracting(choice.cluster.memberIDs).union(choice.marked.filter { items[$0] != nil })
        saveState()
    }

    /// The photos that settling a group would mark.
    func toMark(in cluster: PhotoCluster, keeping keep: some Collection<String>) -> [String] {
        cluster.memberIDs.filter { !keep.contains($0) && !(settings.protectFavorites && items[$0]?.isFavorite == true) }
    }

    /// The photos of a group that aren't marked yet.
    func undecided(in cluster: PhotoCluster) -> [String] { cluster.memberIDs.filter { !marked.contains($0) } }

    /// What to keep of the photos that aren't marked yet. A photo can be in a duplicate group and a series, so the
    /// best of one may already be marked in the other; then this is the best of what's left. Empty only if all are marked.
    func suggestion(in cluster: PhotoCluster) -> [String] {
        let best = keepers(in: cluster).filter { !marked.contains($0) }
        if !best.isEmpty { return best }
        let left = undecided(in: cluster)
        guard left.count > 1 else { return left }
        if cluster.kind == .similar {
            let picks = SeriesRanker.picks(left.map { seriesShot($0, copyGroup[$0]) }, several: settings.severalBest).map(\.id)
            return picks.isEmpty ? [left[0]] : picks
        }
        return [KeeperRanker.best(left.map(copyInfo), rule: settings.keepRule)?.id ?? left[0]]
    }

    private func isOpen(_ c: PhotoCluster) -> Bool {
        toMark(in: c, keeping: suggestion(in: c)).contains { !marked.contains($0) }
    }

    /// Groups with something left to decide: duplicates first, then videos, then series.
    var openGroups: [PhotoCluster] { (duplicates + videoDuplicates + similar).filter(isOpen) }
    var hasOpenGroups: Bool { duplicates.contains(where: isOpen) || videoDuplicates.contains(where: isOpen) || similar.contains(where: isOpen) }

    private func latestDate(_ c: PhotoCluster) -> Date? { c.memberIDs.compactMap { items[$0]?.created }.max() }

    /// Screenshots: Photos' own flag, or signs that survive a Google Photos round trip (filename, PNG at a phone screen's shape).
    func isScreenshot(_ item: PhotoItem, _ record: AnalysisRecord?) -> Bool {
        if item.isVideo { return false }
        if item.isScreenshotSubtype { return true }
        guard let record else { return false }
        let name = record.filename.lowercased()
        if name.contains("screenshot") || name.contains("screen shot") || name.contains("screen_shot")
            || name.contains("screen-shot") || name.hasPrefix("simulator screen") { return true }
        if record.uti == "public.png", record.isUtility == true, item.width > 0, item.height > 0 {
            let ratio = Double(max(item.width, item.height)) / Double(min(item.width, item.height))
            return (1.3...2.4).contains(ratio)
        }
        return false
    }

    func rebuildJunk() {
        var lists: [JunkKind: [(String, Float)]] = [:]
        var shots: [String] = [], util: [String] = []
        let s = settings
        for (id, score) in scores {
            guard let item = items[id], !item.isVideo else { continue }
            let record = records[id]
            if isScreenshot(item, record) { shots.append(id); continue }
            if record?.isUtility == true { util.append(id) }
            if dismissedJunk.contains(id) || (s.protectFavorites && item.isFavorite) { continue }
            if let kind = JunkClassifier.classify(score, sensitivity: { s.sensitivity(for: $0) }) {
                lists[kind, default: []].append((id, score[kind]))
            }
        }
        // Utility photos also flagged as junk are shown under junk only.
        let junkIDs = Set(lists.values.flatMap { $0.map(\.0) })
        junk = lists.mapValues { $0.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }.map(\.0) }
        screenshots = sortedByDate(shots)
        utility = sortedByDate(util.filter { !junkIDs.contains($0) })
    }

    func sorted(_ ids: [String], by sort: PhotoSort) -> [String] {
        switch sort {
        case .newest: return sortedByDate(ids, newestFirst: true)
        case .oldest: return sortedByDate(ids, newestFirst: false)
        case .largest, .smallest:
            let sizes = Dictionary(uniqueKeysWithValues: ids.map { ($0, records[$0]?.fileSize ?? 0) })
            return ids.sorted {
                let a = sizes[$0]!, b = sizes[$1]!
                return a == b ? $0 < $1 : (sort == .largest ? a > b : a < b)
            }
        }
    }

    func sortedByDate(_ ids: [String], newestFirst: Bool = true) -> [String] {
        ids.sorted {
            let a = items[$0]?.created ?? .distantPast, b = items[$1]?.created ?? .distantPast
            return a == b ? $0 < $1 : (newestFirst ? a > b : a < b)
        }
    }

    func copyInfo(_ id: String) -> CopyInfo {
        let item = items[id], record = records[id]
        return CopyInfo(id: id, isFavorite: item?.isFavorite ?? false, hasAdjustments: item?.hasAdjustments ?? false,
                        isLivePhoto: item?.isLivePhoto ?? false, format: Format.fileType(record?.uti ?? ""),
                        pixelCount: item?.pixelCount ?? 0, fileSize: record?.fileSize ?? 0,
                        hasLocation: item?.hasLocation ?? false, created: item?.created, filename: record?.filename ?? "")
    }

    // MARK: - Lookups for views

    func item(_ id: String) -> PhotoItem? { items[id] }
    func asset(_ id: String) -> PHAsset? { assets[id] }
    func record(_ id: String) -> AnalysisRecord? { records[id] }
    func score(_ id: String) -> JunkScores? { scores[id] }

    /// "1 photo", "3 videos", "12 items".
    func describe(_ ids: [String]) -> String {
        let videos = ids.reduce(0) { $0 + (items[$1]?.isVideo == true ? 1 : 0) }
        return count(ids.count, videos == 0 ? "photo" : videos == ids.count ? "video" : "item")
    }

    func count(_ n: Int, _ noun: String) -> String { "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")" }

    func bytes(of ids: some Sequence<String>) -> Int64 { ids.reduce(0) { $0 + (records[$1]?.fileSize ?? 0) } }

    func extras(in clusters: [PhotoCluster]) -> [String] {
        clusters.flatMap { c in
            let keep = Set(keepers(in: c))
            return c.memberIDs.filter { !keep.contains($0) }
        }
    }

    // MARK: - Marking

    func isMarked(_ id: String) -> Bool { marked.contains(id) }

    func toggle(_ id: String) {
        if marked.contains(id) { marked.remove(id) } else { marked.insert(id) }
        saveState()
    }

    func setMarked(_ ids: some Sequence<String>, _ value: Bool, kept: [String] = []) {
        if value { marked.formUnion(ids) } else { marked.subtract(ids) }
        saveState(kept: kept)
    }

    /// Marks every photo except the suggested keeper in each group (favourites stay unless protection is off).
    func markExtras(in clusters: [PhotoCluster]) {
        // Goes by what isn't marked yet, so a group whose best was already marked never ends up marked whole.
        var kept: [String] = []
        let ids = clusters.flatMap { c in
            let keep = Set(suggestion(in: c))
            kept += keep
            return c.memberIDs.filter { !keep.contains($0) }
        }.filter { !(settings.protectFavorites && (items[$0]?.isFavorite ?? false)) }
        setMarked(ids, true, kept: kept)
    }

    /// Marks a list, skipping favourites when protected.
    func markAll(_ ids: [String]) {
        setMarked(ids.filter { !(settings.protectFavorites && (items[$0]?.isFavorite ?? false)) }, true)
    }

    func clearMarks() { marked.removeAll(); saveState() }

    func dismissJunk(_ ids: [String]) {
        dismissedJunk.formUnion(ids)
        marked.subtract(ids)
        saveState(); rebuildJunk()
    }

    func dismissCluster(_ cluster: PhotoCluster) {
        dismissedClusters.insert(cluster.id)
        duplicates.removeAll { $0.id == cluster.id }
        videoDuplicates.removeAll { $0.id == cluster.id }
        similar.removeAll { $0.id == cluster.id }
        saveState()
    }

    func resetDismissed() {
        dismissedJunk.removeAll(); dismissedClusters.removeAll()
        book.shownAgain = nextDate()
        saveState(); rebuildJunk()
        Task { await regroup() }
    }

    // MARK: - Deleting

    /// Deletes the photos you were just asked about, and nothing that was marked since.
    func deleteMarked(_ ids: [String]) async {
        let ids = ids.filter(marked.contains)
        let targets = ids.compactMap { assets[$0] }
        guard !targets.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await PhotoLibrary.shared.delete(targets)
            let bytes = bytes(of: ids), what = describe(ids)
            removeLocally(Set(ids), deleted: true)
            showToast("Deleted \(what) (\(Format.bytes(bytes))). They're in Recently Deleted in Photos for 30 days.")
        } catch {
            let ns = error as NSError
            if ns.domain == "PHPhotosErrorDomain" && ns.code == 3072 {
                showToast("Deletion was cancelled. Nothing was deleted.")
            } else {
                showToast("Photos couldn't delete these: \(error.localizedDescription)", isError: true)
            }
        }
    }

    static let reviewAlbumName = "Sift – Review for Deletion"

    func addMarkedToAlbum() async {
        let targets = marked.compactMap { assets[$0] }
        guard !targets.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await PhotoLibrary.shared.add(targets, toAlbumNamed: Self.reviewAlbumName)
            showToast("Added \(describe(Array(marked))) to the album “\(Self.reviewAlbumName)” in Photos.")
        } catch {
            showToast("Couldn't add to the album: \(error.localizedDescription)", isError: true)
        }
    }

    func toggleFavorite(_ id: String) async {
        guard let asset = assets[id], var item = items[id] else { return }
        do {
            try await PhotoLibrary.shared.setFavorite(asset, !item.isFavorite)
            item.isFavorite.toggle()
            items[id] = item
            if item.isFavorite && settings.protectFavorites { marked.remove(id) }
            saveState()
            rebuildJunk()
            applyClusters(duplicates: duplicates, similar: similar, videos: videoDuplicates)
        } catch {
            showToast("Couldn't change favorite: \(error.localizedDescription)", isError: true)
        }
    }

    /// Leaves out photos that are gone: deleted here just now, or elsewhere.
    private func removeLocally(_ ids: Set<String>, deleted: Bool) {
        // If you recover one from Recently Deleted later, it shouldn't come back marked.
        if deleted { let now = nextDate(); for id in ids { book.marks[id] = Dated(false, now) } }
        for id in ids { items[id] = nil; assets[id] = nil; records[id] = nil; scores[id] = nil; shots[id] = nil }
        marked.subtract(ids)
        dismissedJunk.subtract(ids)
        let store = self.store
        if deleted { Task.detached(priority: .utility) { store.delete(ids: Array(ids)) } }
        func prune(_ clusters: [PhotoCluster]) -> [PhotoCluster] {
            clusters.compactMap { c in
                let left = c.memberIDs.filter { !ids.contains($0) }
                guard left.count > 1 else { return nil }
                guard left.count < c.memberIDs.count else { return c }
                let smaller = PhotoCluster(memberIDs: left, kind: c.kind, spread: c.spread)
                // You chose to keep all of what's left, so don't suggest dropping one of them now.
                let kept = keepers(in: c).filter(left.contains)
                if kept.count == left.count { pickOverrides[smaller.id] = kept }
                return smaller
            }
        }
        applyClusters(duplicates: prune(duplicates), similar: prune(similar), videos: prune(videoDuplicates))
        updateCounts()
        rebuildJunk()
        saveState()
    }

    func resetAnalysis() {
        guard !isBusy else { return }
        store.reset()
        records = [:]; scores = [:]; shots = [:]; checks = [:]; unchecked = []
        duplicates = []; similar = []; videoDuplicates = []; picks = [:]
        lastScan = nil
        updateCounts(); rebuildJunk(); saveState()
        showToast("Analysis cache cleared. Scan to analyze your library again.")
    }

    /// For troubleshooting: describes up to 10 items that have no scan result.
    func describeUnscanned() async -> String {
        let missing = items.values.filter { records[$0.id] == nil }
        var out = ["\(items.count) items, \(missing.count) without results"]
        for item in missing.prefix(10) {
            if let asset = assets[item.id] { out.append(item.id + "\n" + (await PhotoLibrary.shared.diagnose(asset))) }
        }
        return out.joined(separator: "\n")
    }

    // MARK: - Sharing results between Mac and iPhone

    /// The file name results are exported under and picked up from.
    static let sharedResultsName = "Sift Results.sqlite"

    /// Writes every finished result to `url`, keyed by iCloud Photos IDs so another device can find the same
    /// photos. Returns how many were written; photos not in iCloud Photos are left out.
    func exportResults(to url: URL) async -> Int {
        let store = self.store
        let ids = Array(records.keys)
        return await Task.detached(priority: .userInitiated) {
            var idMap: [String: String] = [:]
            idMap.reserveCapacity(ids.count)
            for start in stride(from: 0, to: ids.count, by: 1000) {
                let chunk = Array(ids[start..<min(start + 1000, ids.count)])
                for (local, result) in PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: chunk) {
                    if case .success(let cloud) = result { idMap[local] = cloud.stringValue }
                }
            }
            print("iCloud IDs found for \(idMap.count) of \(ids.count) items")
            return store.export(to: url, idMap: idMap)
        }.value
    }

    /// Adds results exported on another device. A result is used only if the photo here has the same
    /// dimensions, dates, edit state and length, so nothing is applied to a different or edited photo.
    @discardableResult
    func importResults(from url: URL) async -> Int? {
        guard loaded, !isScanning, phase == .idle else { return nil }
        phase = .loading
        let store = self.store
        let signatures = items.mapValues(\.signature)
        let added: Int? = await Task.detached(priority: .userInitiated) {
            guard let entries = AnalysisStore.exportedEntries(at: url) else { return nil }
            var idMap: [String: String] = [:]
            idMap.reserveCapacity(entries.count)
            let clouds = entries.map { PHCloudIdentifier(stringValue: $0.id) }
            for start in stride(from: 0, to: clouds.count, by: 1000) {
                let chunk = Array(clouds[start..<min(start + 1000, clouds.count)])
                for (cloud, result) in PHPhotoLibrary.shared().localIdentifierMappings(for: chunk) {
                    if case .success(let local) = result { idMap[cloud.stringValue] = local }
                }
            }
            return store.importResults(from: url, idMap: idMap, signatures: signatures)
        }.value
        phase = .idle
        guard let added else {
            showToast("That file isn't a Sift results file.", isError: true)
            return nil
        }
        loaded = false
        await loadLibrary()
        let left = pendingCount
        showToast("Added \(added.formatted()) results from your other device."
                  + (left > 0 ? " \(left.formatted()) items still need scanning here." : " Everything is scanned."))
        return added
    }

    // MARK: - Persistence & messages

    /// One at a time, so an older state never replaces a newer one.
    private static let saving = DispatchQueue(label: "Sift.state", qos: .utility)

    /// `kept` are photos you just chose to keep. That counts as a choice even though they weren't marked.
    private func saveState(kept: [String] = []) {
        guard DeviceSync.isAllowed else { return }   // layout tests never change your choices
        let isNew = noteChoices(kept)
        let state = SavedState(marked: marked, dismissedJunk: dismissedJunk, dismissedClusters: dismissedClusters, lastScan: lastScan,
                               pickOverrides: pickOverrides, book: book, markedBy: markedBy, cloudNames: cloudNames, others: others)
        Self.saving.async {
            if let data = try? JSONEncoder().encode(state) { try? data.write(to: SavedState.url, options: .atomic) }
        }
        guard isNew, sync.isOn else { return }
        syncSoon?.cancel()
        syncSoon = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { await self?.syncNow() }
        }
    }

    // MARK: - Sharing choices with your other devices

    private func nextDate() -> Date {
        latestSeen = max(Date(), latestSeen.addingTimeInterval(0.001))
        return latestSeen
    }

    /// Writes down what you changed since last time, and when. Returns whether there was anything.
    private func noteChoices(_ kept: [String]) -> Bool {
        let now = nextDate()
        // Photos that merely aren't here anymore say nothing about what you want.
        var changed = marked.symmetricDifference(noted.marked).filter { items[$0] != nil || !loaded }
        let new = changed.filter(marked.contains)
        changed.formUnion(kept.lazy.filter { self.items[$0] != nil })
        if !new.isEmpty {
            // You marked the last of a group here and saw the rest was marked, so all of it is your choice.
            for c in duplicates + videoDuplicates + similar where c.memberIDs.allSatisfy(marked.contains) && c.memberIDs.contains(where: new.contains) {
                changed.formUnion(c.memberIDs)
            }
        }
        for id in changed { book.marks[id] = Dated(marked.contains(id), now); markedBy[id] = nil }
        for id in dismissedJunk.subtracting(noted.junk) { book.notJunk[id] = now }
        for id in dismissedClusters.subtracting(noted.clusters) { if let key = GroupKey(clusterID: id) { book.notDuplicates[key] = now } }
        if pickOverrides != noted.picks {
            for id in Set(pickOverrides.keys).union(noted.picks.keys) where pickOverrides[id] != noted.picks[id] {
                if let key = GroupKey(clusterID: id) { book.keeps[key] = Dated(pickOverrides[id] ?? [], now) }
            }
        }
        noted = Choices(marked: marked, junk: dismissedJunk, clusters: dismissedClusters, picks: pickOverrides)
        defer { notedBook = book }
        return book != notedBook
    }

    func setSync(_ on: Bool) {
        sync.turn(on: on)
        adopted = []
        if on { Task { await syncNow() } }
    }

    private var canSync: Bool { sync.isOn && DeviceSync.isAllowed && loaded && phase != .loading && phase != .grouping && !isWorking && !isConfirming }

    /// Sends your latest choices to your other devices and picks up theirs. Never deletes anything.
    func syncNow() async {
        guard canSync, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        let nameless = book.photos.subtracting(named)
        if !nameless.isEmpty {
            let names = await Task.detached(priority: .utility) { PhotoLibrary.cloudNames(for: Array(nameless)) }.value
            cloudNames.merge(names) { _, new in new }
            named.formUnion(nameless)
        }
        do {
            let mine = book, names = cloudNames
            let shared = await Task.detached(priority: .utility) { mine.renamed(names) }.value
            for book in try await sync.exchange(shared) { others[book.device] = book }
            let theirs = Array(others.values)
            let unknown = theirs.reduce(into: Set<String>()) { $0.formUnion($1.photos) }.filter { cloudPhotos[$0] == nil && !unknownNames.contains($0) }
            if !unknown.isEmpty {
                let photos = await Task.detached(priority: .utility) { PhotoLibrary.photos(named: Array(unknown)) }.value
                cloudPhotos.merge(photos) { _, new in new }
                unknownNames.formUnion(unknown.filter { photos[$0] == nil })
            }
            guard canSync else { return }
            adopt(theirs.map { $0.renamed(cloudPhotos) })
            sync.succeeded(others: Set(theirs.map(\.name)).sorted())
        } catch { sync.failed(error) }
    }

    /// Takes over the latest choices of all devices.
    private func adopt(_ books: [ChoiceBook]) {
        let books = books.sorted { $0.device < $1.device }
        guard books + [book] != adopted else { return }
        for book in books {
            latestSeen = max(latestSeen, book.latest ?? .distantPast)
        }
        let merged = MergedChoices(books + [book])
        let before = Choices(marked: marked, junk: dismissedJunk, clusters: dismissedClusters, picks: pickOverrides)
        let groups = duplicates + videoDuplicates + similar

        var marked = marked, by: [String: String] = [:]
        for (id, mark) in merged.marks {
            guard let item = items[id] else { continue }
            let elsewhere = mark.device != book.device
            if !mark.on { marked.remove(id) } else if elsewhere, settings.protectFavorites, item.isFavorite { continue } else {
                marked.insert(id)
                if elsewhere { by[id] = mark.device }
            }
        }
        if marked != self.marked { self.marked = marked }
        if by != markedBy { markedBy = by }
        dismissedJunk = merged.notJunk
        dismissedClusters = Set(merged.notDuplicates.map(\.clusterID))
        pickOverrides = Dictionary(uniqueKeysWithValues: merged.keeps.map { ($0.key.clusterID, $0.value) })
        noted = Choices(marked: marked, junk: dismissedJunk, clusters: dismissedClusters, picks: pickOverrides)

        if dismissedJunk != before.junk { rebuildJunk() }
        applyClusters(duplicates: duplicates, similar: similar, videos: videoDuplicates)
        // Groups that were hidden have to be found again first.
        if !before.clusters.isSubset(of: dismissedClusters) { Task { await regroup() } }
        saveState()
        adopted = books + [book]

        let left = Set((duplicates + videoDuplicates + similar).map(\.id))
        let changes = marked.symmetricDifference(before.marked).count + dismissedJunk.symmetricDifference(before.junk).count { items[$0] != nil }
            + groups.count { !left.contains($0.id) || pickOverrides[$0.id] != before.picks[$0.id] }
        if changes > 0, toast == nil {
            let names = Set(books.map(\.name)), from = names.count == 1 ? "your \(names.first!)" : "your other devices"
            showToast("Picked up \(count(changes, "choice")) from \(from).")
        }
    }

    /// If one device marked one copy and another device the other, both would go. So the best one stays.
    private func spareOneOfEach() {
        guard !markedBy.isEmpty else { return }
        var spared: [String] = []
        for c in duplicates + videoDuplicates + similar
        where MergedChoices.markedBetweenDevices(c.memberIDs, marked: marked, by: { markedBy[$0] ?? book.device }) {
            guard let best = keepers(in: c).first else { continue }
            marked.remove(best)
            spared.append(best)
        }
        guard !spared.isEmpty else { return }
        saveState(kept: spared)
        showToast("Each copy of \(count(spared.count, "group")) was marked on a different device, so Sift unmarked the best one.")
    }

    /// "3 of these were marked on your Mac." Nil if you marked all of them here.
    var markedElsewhereNote: String? {
        let there = marked.filter { markedBy[$0] != nil }
        guard !there.isEmpty else { return nil }
        let names = Set(there.compactMap { others[markedBy[$0]!]?.name })
        let place = names.count == 1 ? "your \(names.first!)" : "your other devices"
        if there.count == marked.count { return there.count == 1 ? "This was marked on \(place)." : "All of these were marked on \(place)." }
        return "\(there.count.formatted()) of these \(there.count == 1 ? "was" : "were") marked on \(place)."
    }

    /// Leaves out photos deleted on another device or in Photos since the library was read.
    func dropMissing() async {
        func canDrop() -> Bool { loaded && phase == .idle && !isScanning && !isWorking && !isConfirming }
        guard canDrop() else { return }
        let includeHidden = settings.includeHidden
        let here = await Task.detached(priority: .utility) { Set(PhotoLibrary.shared.fetchPhotos(includeHidden: includeHidden).map(\.localIdentifier)) }.value
        guard canDrop(), settings.includeHidden == includeHidden, !here.isEmpty else { return }
        let missing = Set(items.keys).subtracting(here)
        if !missing.isEmpty { removeLocally(missing, deleted: false) }
    }

    func showToast(_ message: String, isError: Bool = false) {
        let t = Toast(message: message, isError: isError)
        toast = t
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 10 : 7))
            if self?.toast == t { self?.toast = nil }
        }
    }
}

/// How a group was before it was settled, for undoing.
struct GroupChoice {
    let cluster: PhotoCluster
    let marked: Set<String>
    let override: [String]?
    let picks: [SeriesPick]?
}

/// How a list of photos is ordered.
enum PhotoSort: String, CaseIterable, Identifiable {
    case newest = "Newest first", oldest = "Oldest first", largest = "Largest first", smallest = "Smallest first"
    var id: String { rawValue }
    var bySize: Bool { self == .largest || self == .smallest }
}

enum Format {
    /// 75 -> "1:15".
    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    /// "public.heic" -> "HEIC", "public.jpeg" -> "JPEG".
    static func fileType(_ uti: String) -> String {
        switch uti.lowercased() {
        case "": return ""
        case "public.jpeg", "public.jpg": return "JPEG"
        case "public.heic", "public.heics": return "HEIC"
        case "public.heif": return "HEIF"
        case "public.png": return "PNG"
        case "com.apple.quicktime-movie": return "MOV"
        case "public.mpeg-4": return "MP4"
        case "com.apple.m4v-video": return "M4V"
        case "com.compuserve.gif": return "GIF"
        case "public.tiff": return "TIFF"
        case "com.adobe.raw-image", "com.apple.raw-image": return "RAW"
        default:
            if let t = UTType(uti), let ext = t.preferredFilenameExtension { return ext.uppercased() }
            return uti.components(separatedBy: ".").last?.uppercased() ?? uti
        }
    }
    /// "2 years", "5 days", "3 hours".
    static func gap(_ t: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.year, .month, .day, .hour]
        f.unitsStyle = .full
        f.maximumUnitCount = 1
        return f.string(from: abs(t)) ?? ""
    }
    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    static let date: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()
    static let month: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("MMMM yyyy"); return f }()
    static func duration(_ t: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = t > 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .short
        f.maximumUnitCount = 2
        return f.string(from: t) ?? ""
    }
}

/// Lets a limited number of jobs run at once; the rest wait their turn.
actor Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []
    init(_ limit: Int) { free = limit }

    private func enter() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    private func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
    nonisolated func run<R: Sendable>(_ job: @Sendable () -> R) async -> R {
        await enter()
        let result = autoreleasepool { job() }
        await leave()
        return result
    }
}
