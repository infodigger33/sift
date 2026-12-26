import Foundation

/// A choice and when it was made.
public struct Dated<Value: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public var value: Value
    public var date: Date
    public init(_ value: Value, _ date: Date) { self.value = value; self.date = date }
}

/// A group as a set of photos, so it's recognized whatever order they're in.
public struct GroupKey: Codable, Sendable, Hashable {
    public let kind: ClusterKind
    public let members: [String]

    public init(kind: ClusterKind, members: some Sequence<String>) {
        self.kind = kind
        self.members = Set(members).sorted()
    }
    public init(_ cluster: PhotoCluster) { self.init(kind: cluster.kind, members: cluster.memberIDs) }

    /// Reads a `PhotoCluster.id`.
    public init?(clusterID: String) {
        guard let colon = clusterID.firstIndex(of: ":"), let kind = ClusterKind(rawValue: String(clusterID[..<colon])) else { return nil }
        self.init(kind: kind, members: clusterID[clusterID.index(after: colon)...].split(separator: ",").map(String.init))
    }
    public var clusterID: String { PhotoCluster(memberIDs: members, kind: kind, spread: 0).id }
}

/// Everything decided on one device. Each device writes only its own book and reads the others', so two devices never
/// write to the same file. For every photo or group, the latest choice counts.
public struct ChoiceBook: Codable, Sendable, Equatable {
    /// Tells devices apart.
    public var device: String
    /// "Mac" or "iPhone".
    public var name: String
    /// Marked for deletion or not. "Not" is written down as well, for a photo you chose to keep.
    public var marks: [String: Dated<Bool>] = [:]
    /// Photos that aren't blurry, dark or accidental after all.
    public var notJunk: [String: Date] = [:]
    public var notDuplicates: [GroupKey: Date] = [:]
    /// The photos to keep in a group. Empty means Sift's own suggestion again.
    public var keeps: [GroupKey: Dated<[String]>] = [:]
    /// When hidden groups and photos were last shown again. Anything hidden before that doesn't count.
    public var shownAgain: Date?

    public init(device: String, name: String) { self.device = device; self.name = name }

    /// Every photo mentioned.
    public var photos: Set<String> {
        var ids = Set(marks.keys).union(notJunk.keys)
        for key in notDuplicates.keys { ids.formUnion(key.members) }
        for key in keeps.keys { ids.formUnion(key.members) }
        return ids
    }

    public var latest: Date? {
        [marks.values.map(\.date).max(), notJunk.values.max(), notDuplicates.values.max(), keeps.values.map(\.date).max(), shownAgain]
            .compactMap { $0 }.max()
    }

    /// The same choices under the names another device (or iCloud) knows the photos by. Photos without one are left out.
    public func renamed(_ names: [String: String]) -> ChoiceBook {
        var out = ChoiceBook(device: device, name: name)
        out.shownAgain = shownAgain
        for (id, mark) in marks {
            guard let new = names[id] else { continue }
            if let there = out.marks[new], there.date >= mark.date { continue }
            out.marks[new] = mark
        }
        for (id, date) in notJunk { if let new = names[id] { out.notJunk[new] = max(out.notJunk[new] ?? date, date) } }
        for (key, date) in notDuplicates {
            // Photos that aren't copies of each other still aren't once one of them is gone.
            let new = GroupKey(kind: key.kind, members: key.members.compactMap { names[$0] })
            if new.members.count > 1 { out.notDuplicates[new] = max(out.notDuplicates[new] ?? date, date) }
        }
        for (key, keep) in keeps {
            let members = key.members.compactMap { names[$0] }, kept = keep.value.compactMap { names[$0] }
            guard members.count == key.members.count, kept.count == keep.value.count else { continue }
            let new = GroupKey(kind: key.kind, members: members)
            if let there = out.keeps[new], there.date >= keep.date { continue }
            out.keeps[new] = Dated(kept, keep.date)
        }
        return out
    }
}

/// What several devices decided together.
public struct MergedChoices: Sendable, Equatable {
    public struct Mark: Sendable, Equatable {
        public let on: Bool
        /// The device that decided this.
        public let device: String
        let date: Date
    }
    public private(set) var marks: [String: Mark] = [:]
    public private(set) var notJunk: Set<String> = []
    public private(set) var notDuplicates: Set<GroupKey> = []
    public private(set) var keeps: [GroupKey: [String]] = [:]

    public init(_ books: [ChoiceBook]) {
        let shownAgain = books.compactMap(\.shownAgain).max() ?? .distantPast
        var kept: [GroupKey: (keep: Dated<[String]>, device: String)] = [:]
        // Always in the same order, so every device ends up with the same answer.
        for book in books.sorted(by: { $0.device < $1.device }) {
            for (id, mark) in book.marks {
                if let there = marks[id] {
                    // Decided at the same moment: not marked is the safe answer.
                    guard mark.date > there.date || (mark.date == there.date && there.on && !mark.value) else { continue }
                }
                marks[id] = Mark(on: mark.value, device: book.device, date: mark.date)
            }
            for (id, date) in book.notJunk where date > shownAgain { notJunk.insert(id) }
            for (key, date) in book.notDuplicates where date > shownAgain { notDuplicates.insert(key) }
            for (key, keep) in book.keeps {
                if let there = kept[key], there.keep.date >= keep.date { continue }
                kept[key] = (keep, book.device)
            }
        }
        keeps = kept.mapValues(\.keep.value).filter { !$0.value.isEmpty }
    }

    /// True if every photo of a group is marked, but no single device decided that: one marked some, another the rest.
    /// Then one of them has to be kept after all.
    public static func markedBetweenDevices(_ members: [String], marked: Set<String>, by device: (String) -> String) -> Bool {
        members.count > 1 && members.allSatisfy(marked.contains) && Set(members.map(device)).count > 1
    }
}

/// Finds out whether a group was marked "Not duplicates", also when only some of those photos are left.
public struct HiddenGroups: Sendable {
    private var groups: [Set<String>] = []
    private var kinds: [ClusterKind] = []
    private var byPhoto: [String: [Int]] = [:]

    public init(_ keys: some Sequence<GroupKey>) {
        for key in keys {
            for id in key.members { byPhoto[id, default: []].append(groups.count) }
            groups.append(Set(key.members)); kinds.append(key.kind)
        }
    }

    public func contains(_ cluster: PhotoCluster) -> Bool {
        guard let first = cluster.memberIDs.first, let candidates = byPhoto[first] else { return false }
        return candidates.contains { kinds[$0] == cluster.kind && groups[$0].isSuperset(of: cluster.memberIDs) }
    }
}
