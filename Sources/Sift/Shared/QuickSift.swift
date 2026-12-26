import SwiftUI
import SiftCore

/// Where you are in Quick Sift. Lives as long as the app, so switching tabs doesn't lose your place.
@MainActor
@Observable
final class QuickSiftSession {
    /// Groups you kept or skipped since opening the app.
    private(set) var handled: Set<String> = []
    private(set) var skipped: Set<String> = []
    /// The groups still to go, kept up to date by `QueueWatcher`.
    var open: [String] = []
    private var history: [(id: String, choice: GroupChoice?)] = []
    var canUndo: Bool { !history.isEmpty }

    func queue(_ model: AppModel) -> [PhotoCluster] { model.openGroups.filter { !handled.contains($0.id) } }

    func keep(_ ids: [String], in cluster: PhotoCluster, model: AppModel) {
        history.append((cluster.id, model.settle(cluster, keeping: ids)))
        handled.insert(cluster.id)
    }

    func skip(_ cluster: PhotoCluster) {
        history.append((cluster.id, nil))
        handled.insert(cluster.id); skipped.insert(cluster.id)
    }

    /// Returns the group that is open again.
    func undo(model: AppModel) -> String? {
        guard let last = history.popLast() else { return nil }
        if let choice = last.choice { model.undo(choice) }
        handled.remove(last.id); skipped.remove(last.id)
        return last.id
    }

    /// Forgets steps whose group is gone, because its photos were deleted or it was hidden.
    func prune(_ model: AppModel) {
        let known = Set((model.duplicates + model.videoDuplicates + model.similar).map(\.id))
        if history.contains(where: { !known.contains($0.id) }) { history.removeAll { !known.contains($0.id) } }
        if !skipped.isSubset(of: known) { skipped.formIntersection(known) }
    }

    func revisitSkipped() {
        handled.subtract(skipped)
        history.removeAll { skipped.contains($0.id) && $0.choice == nil }
        skipped = []
    }
}

/// The group on screen and what you've chosen in it so far.
struct QuickSiftHand {
    /// Stays put while its photos animate away.
    var current: PhotoCluster?
    /// The photos in the order shown, the big one first.
    private(set) var order: [String] = []
    private(set) var keep: Set<String> = []
    private(set) var changed = false

    /// In the order shown.
    var kept: [String] { order.filter(keep.contains) }

    /// Shows the first open group, unless the one on screen is still open.
    @MainActor mutating func deal(_ session: QuickSiftSession, _ model: AppModel, showing id: String? = nil) {
        if model.phase == .idle { session.prune(model) }
        let queue = session.queue(model)
        if id == nil, let current, queue.contains(current) { return }
        let next = queue.first { $0.id == id } ?? queue.first
        current = next
        // Photos already marked elsewhere are decided, so they stay out of it.
        let best = next.map(model.suggestion) ?? []
        order = best + (next.map(model.arranged) ?? []).filter { !best.contains($0) && !model.marked.contains($0) }
        keep = Set(best)
        changed = next.map { model.isKeeperOverridden($0) && !keep.isDisjoint(with: model.keepers(in: $0)) } ?? false
    }

    /// Puts another photo in the big spot. It takes over from the one that was there.
    mutating func choose(_ id: String) {
        guard let i = order.firstIndex(of: id), i > 0 else { return }
        if !keep.contains(id) { keep.remove(order[0]); keep.insert(id); changed = true }
        order.swapAt(0, i)
    }

    mutating func keepToo(_ id: String) { keep.insert(id); changed = true }
    mutating func dontKeep(_ id: String) { keep.remove(id); changed = true }

    /// "Marks 2 others. Nothing is deleted until you confirm."
    @MainActor func note(_ model: AppModel) -> String {
        let marks = current.map { model.toMark(in: $0, keeping: keep).filter(order.contains).count } ?? 0
        return marks == 0 ? "Nothing gets marked." : "Marks \(marks.formatted()) \(marks == 1 ? "other" : "others"). Nothing is deleted until you confirm."
    }

    var keepTitle: String { keep.count == 1 ? "Keep This One" : keep.count == order.count ? "Keep All \(keep.count)" : "Keep These \(keep.count)" }
}

extension AppModel {
    /// How a photo compares, most telling first, in case there's only room for one: "Smaller" says more than "JPEG".
    func notes(_ id: String, in cluster: PhotoCluster) -> [CopyFact] {
        func rank(_ f: CopyFact) -> Int { f.good ? 3 : f.text == "Smaller" ? 0 : f.symbol != nil ? 1 : 2 }
        return facts(id, in: cluster).enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// "Jul 18, 2026 at 2:09 PM · 4032×3024 · HEIC · 2.7 MB"
    func dateAndSpecs(_ id: String) -> String {
        SectionInfo.join(item(id)?.created?.formatted(date: .abbreviated, time: .shortened), specs(id))
    }
}

/// Finds the groups still to go. On its own so that dragging a photo doesn't look through a big library on every frame.
struct QueueWatcher: View {
    @Environment(AppModel.self) private var model
    @Environment(QuickSiftSession.self) private var session

    var body: some View {
        Color.clear.onChange(of: session.queue(model).map(\.id), initial: true) { _, now in session.open = now }
    }
}

/// What speaks for the big photo. Green sets it apart from the others, amber is a reason to pick another,
/// and plain is just as true of the rest.
struct PickTag: View {
    let fact: CopyFact
    var font = Font.caption

    var body: some View {
        HStack(spacing: 4) {
            if let symbol = fact.symbol { Image(systemName: symbol).imageScale(.small) }
            Text(fact.text)
        }
        .font(font.weight(.semibold))
        .lineLimit(1)
        .foregroundStyle(fact.setsApart && !fact.good ? Color(rgb: 0x2B1408) : .white)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(!fact.setsApart ? .white.opacity(0.16) : fact.good ? Color(rgb: 0x187C35) : Color(rgb: 0xFFB648), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityHint(fact.help)
    }
}
