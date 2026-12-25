import Foundation

public struct GroupingItem: Sendable {
    public var id: String
    public var created: Date?
    public var width: Int
    public var height: Int
    public var pHash: UInt64
    public var dHash: UInt64
    public var featurePrint: [Float]?
    public var thumbnail: [UInt8]?
    public var meanLuma: Float
    public var sharpness: Float
    public var isScreenshot: Bool
    /// File type (e.g. "public.heic"). A different type or size marks a converted copy.
    public var format: String
    /// Video length in seconds; 0 for photos. Videos only match videos of the same length.
    public var duration: Double
    /// Contrast of the frame used for matching. Flat frames (black, white) say little about the content.
    public var contrast: Float
    /// Original file name (e.g. "IMG_3371.MOV"). Used for videos, whose preview frame is unreliable.
    public var name: String

    public init(id: String, created: Date?, width: Int, height: Int, pHash: UInt64, dHash: UInt64,
                featurePrint: [Float]?, thumbnail: [UInt8]?, meanLuma: Float, sharpness: Float, isScreenshot: Bool,
                format: String = "", duration: Double = 0, contrast: Float = 1, name: String = "") {
        self.id = id; self.created = created; self.width = width; self.height = height
        self.pHash = pHash; self.dHash = dHash; self.featurePrint = featurePrint; self.thumbnail = thumbnail
        self.meanLuma = meanLuma; self.sharpness = sharpness; self.isScreenshot = isScreenshot; self.format = format
        self.duration = duration; self.contrast = contrast; self.name = name
    }

    /// File name without extension or copy suffix, lowercased: "IMG_3371.MOV" and "img_3371 (1).mp4" -> "img_3371".
    public var nameStem: String {
        var s = name.lowercased()
        if let dot = s.lastIndex(of: "."), s.distance(from: dot, to: s.endIndex) <= 6 { s = String(s[..<dot]) }
        if let range = s.range(of: #"(\s*\(\d+\)|-edited|~\d+|-copy| copy)$"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        return s
    }

    /// Re-encoded copies keep their length to within a few frames.
    func sameLength(as other: GroupingItem) -> Bool {
        guard duration > 0 || other.duration > 0 else { return true }
        guard duration > 0, other.duration > 0 else { return false }
        let diff = abs(duration - other.duration)
        // A plain black or white opening frame could belong to any video: then the length must match closely.
        if contrast < 0.05 || other.contrast < 0.05 { return diff <= 0.1 }
        return diff <= max(0.5, 0.01 * max(duration, other.duration))
    }
}

/// Duplicate thresholds. Measured on a real 76,000-photo library: re-saved copies of the same size are almost
/// pixel-identical (thumbnail difference < 1.5), while consecutive camera frames usually differ by 2 - 10.
/// Converted or resized copies (HEIC -> JPEG/WEBP, downscaled) drift more, so they get looser limits.
public struct GroupingOptions: Codable, Sendable, Equatable {
    /// Max perceptual-hash distance (of 64 bits) for duplicate candidates.
    public var duplicateHashRadius = 10
    /// Same size and format: mean thumbnail pixel difference (0 - 255) and feature-print distance.
    public var sameSizePixelDifference: Float = 1.5
    public var sameSizeDistance: Float = 0.15
    /// Resized or converted copies.
    public var convertedPixelDifference: Float = 3.5
    public var convertedDistance: Float = 0.6
    /// Screenshots (same layout, different text is common): stricter.
    public var screenshotPixelDifference: Float = 1.0
    public var screenshotDistance: Float = 0.12
    /// Close-up comparison (`PairCheck`): the most the worst spot of a copy may differ, 0 - 255. Measured on the same
    /// library: re-saved copies stay under 6, burst frames and changed screens start around 14.
    public var closeUpLimit: Float = 9
    /// Max feature-print distance for "similar shots".
    public var similarDistance: Float = 0.42
    /// Photos taken further apart than this are never "similar shots".
    public var similarWindow: TimeInterval = 120
    public var findSimilar = true

    public init() {}

    public static let strict: GroupingOptions = {
        var o = GroupingOptions(); o.duplicateHashRadius = 6
        o.sameSizePixelDifference = 0.8; o.sameSizeDistance = 0.08; o.convertedPixelDifference = 2.5; o.convertedDistance = 0.4
        o.screenshotPixelDifference = 0.6; o.screenshotDistance = 0.08; o.similarDistance = 0.32; o.similarWindow = 30; o.closeUpLimit = 6; return o
    }()
    public static let normal = GroupingOptions()
    public static let loose: GroupingOptions = {
        var o = GroupingOptions(); o.duplicateHashRadius = 14
        o.sameSizePixelDifference = 3; o.sameSizeDistance = 0.3; o.convertedPixelDifference = 6; o.convertedDistance = 0.75
        o.screenshotPixelDifference = 2.5; o.screenshotDistance = 0.25; o.similarDistance = 0.55; o.similarWindow = 300; o.closeUpLimit = 13; return o
    }()
}

/// Two photos that might be copies and need a close look (`PairCheck`) to be sure.
public struct PairCandidate: Sendable, Hashable {
    public var a: String
    public var b: String
    /// Quarter turns that line `b` up with `a`.
    public var turns: Int
    public init(_ a: String, _ b: String, turns: Int = 0) {
        // Order only matters for a quarter turn: upright and upside down work the same both ways.
        (self.a, self.b) = turns % 2 == 0 && b < a ? (b, a) : (a, b)
        self.turns = turns
    }
}

public struct GroupingResult: Sendable {
    public var duplicates: [PhotoCluster]
    public var similar: [PhotoCluster]
    /// Possible copies nobody has looked at up close yet.
    public var unchecked: [PairCandidate]
}

public enum ClusterKind: String, Codable, Sendable { case duplicate, similar }

public struct PhotoCluster: Sendable, Identifiable, Hashable {
    /// Stable identity: the sorted member IDs joined. A changed membership is a new cluster.
    public var id: String
    public var memberIDs: [String]
    public var kind: ClusterKind
    /// Largest feature-print distance between a member and the first member (0 = identical-looking).
    public var spread: Float

    public init(memberIDs: [String], kind: ClusterKind, spread: Float) {
        self.memberIDs = memberIDs; self.kind = kind; self.spread = spread
        self.id = kind.rawValue + ":" + memberIDs.sorted().joined(separator: ",")
    }
}

/// BK-tree over 64-bit hashes: finds every hash within a Hamming radius without comparing all pairs.
/// Children are stored in a flat table (65 possible distances per node), which is much faster than dictionaries.
public struct HashTree: Sendable {
    private var hashes: [UInt64] = []
    private var items: [[Int]] = []
    private var children: [Int32] = []   // node * 65 + distance -> child node, or -1

    public init() {}

    public mutating func insert(_ hash: UInt64, item: Int) {
        func addNode() -> Int {
            hashes.append(hash); items.append([item])
            children.append(contentsOf: repeatElement(-1, count: 65))
            return hashes.count - 1
        }
        guard !hashes.isEmpty else { _ = addNode(); return }
        var current = 0
        while true {
            let d = Hash64.distance(hash, hashes[current])
            if d == 0 { items[current].append(item); return }
            let child = children[current * 65 + d]
            if child >= 0 { current = Int(child); continue }
            let node = addNode()
            children[current * 65 + d] = Int32(node)
            return
        }
    }

    public func query(_ hash: UInt64, radius: Int) -> [Int] {
        guard !hashes.isEmpty else { return [] }
        var stack = [0], out: [Int] = []
        while let node = stack.popLast() {
            let d = Hash64.distance(hash, hashes[node])
            if d <= radius { out.append(contentsOf: items[node]) }
            let base = node * 65
            for edge in max(1, d - radius)...min(64, d + radius) {
                let child = children[base + edge]
                if child >= 0 { stack.append(Int(child)) }
            }
        }
        return out
    }
}

/// Multi-index hashing: finds all 64-bit hashes within a Hamming radius by splitting each hash into four
/// 16-bit blocks. Two hashes within radius r must agree to within r/4 bits on at least one block, so only
/// buckets near the query's blocks are visited.
public struct HashIndex: Sendable {
    private var buckets: [[[Int32]]]      // block -> 16-bit key -> items
    private let hashes: [UInt64]
    private let radius: Int
    private let masks: [UInt16]

    public init(_ hashes: [UInt64], radius: Int) {
        self.hashes = hashes
        self.radius = radius
        var buckets = [[[Int32]]](repeating: [[Int32]](repeating: [], count: 65536), count: 4)
        for (i, h) in hashes.enumerated() {
            for b in 0..<4 { buckets[b][Int((h >> (16 * UInt64(b))) & 0xFFFF)].append(Int32(i)) }
        }
        self.buckets = buckets
        // All 16-bit masks with at most radius/4 bits set.
        let perBlock = radius / 4
        masks = (0...0xFFFF).compactMap { m in m.nonzeroBitCount <= perBlock ? UInt16(m) : nil }
    }

    /// Items within the radius of item `i` (including `i` and any identical hashes).
    public func neighbors(of i: Int) -> [Int] { neighbors(ofHash: hashes[i], within: radius) }

    /// Items within `limit` (at most the index's radius) of any hash.
    public func neighbors(ofHash h: UInt64, within limit: Int) -> [Int] {
        let perBlock = limit / 4
        var seen = Set<Int32>()
        var out: [Int] = []
        for b in 0..<4 {
            let key = UInt16(truncatingIfNeeded: h >> (16 * UInt64(b)))
            for m in masks where m.nonzeroBitCount <= perBlock {
                for j in buckets[b][Int(key ^ m)] where seen.insert(j).inserted {
                    if Hash64.distance(h, hashes[Int(j)]) <= limit { out.append(Int(j)) }
                }
            }
        }
        return out
    }
}

struct UnionFind {
    var parent: [Int]
    init(_ n: Int) { parent = Array(0..<n) }
    mutating func find(_ x: Int) -> Int {
        var x = x
        while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
        return x
    }
    mutating func union(_ a: Int, _ b: Int) {
        let ra = find(a), rb = find(b)
        if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
    }
}

public enum Grouper {
    public static func cluster(_ items: [GroupingItem], options: GroupingOptions = .normal,
                               progress: (Double) -> Void = { _ in }) -> (duplicates: [PhotoCluster], similar: [PhotoCluster]) {
        let r = group(items, options: options, progress: progress)
        return (r.duplicates, r.similar)
    }

    /// Groups copies and similar shots. `checks` holds close-up comparisons made so far: they overrule the quick
    /// comparison both ways. Pairs still worth a close look come back as `unchecked`; until then the quick answer counts.
    public static func group(_ items: [GroupingItem], options: GroupingOptions = .normal,
                             checks: [PairCandidate: PairDifference] = [:],
                             progress: (Double) -> Void = { _ in }) -> GroupingResult {
        let n = items.count
        guard n > 1 else { return GroupingResult(duplicates: [], similar: [], unchecked: []) }
        // Always the same order, so the same photos give the same groups on every launch.
        let items = items.sorted { a, b in
            let ta = a.created ?? .distantPast, tb = b.created ?? .distantPast
            return ta == tb ? a.id < b.id : ta < tb
        }

        func aspectClose(_ a: GroupingItem, _ b: GroupingItem, tolerance: Double) -> Bool {
            guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return true }
            let ra = Double(a.width) / Double(a.height), rb = Double(b.width) / Double(b.height)
            return abs(log(ra / rb)) <= tolerance
        }
        /// Same aspect ratio, ignoring rotation (a video can be stored sideways with a rotation flag).
        func sameShape(_ a: GroupingItem, _ b: GroupingItem) -> Bool {
            guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return true }
            let ra = Double(max(a.width, a.height)) / Double(min(a.width, a.height))
            let rb = Double(max(b.width, b.height)) / Double(min(b.width, b.height))
            return abs(log(ra / rb)) <= 0.03
        }
        /// Captured the same second, or shifted by whole time-zone steps (a wrong time zone on import).
        func sameMoment(_ a: GroupingItem, _ b: GroupingItem) -> Bool {
            guard let ta = a.created, let tb = b.created else { return false }
            let dt = Int(abs(ta.timeIntervalSince(tb)).rounded())
            return dt <= 2 || (dt >= 899 && dt <= 15 * 3600 + 1 && (dt % 900 <= 1 || dt % 900 >= 899))
        }
        func fpDistance(_ i: Int, _ j: Int) -> Float? {
            guard let a = items[i].featurePrint, let b = items[j].featurePrint else { return nil }
            return ImageAnalyzer.distance(a, b)
        }
        /// Same picture, possibly re-compressed, resized or converted: matching layout, brightness, detail level and content.
        /// `relaxed` (matching capture time) loosens limits for converted copies only, never for same-size
        /// pairs, which taken the same second are usually burst frames.
        func isDuplicate(_ i: Int, _ j: Int, relaxed: Bool = false) -> Bool {
            let a = items[i], b = items[j]
            guard a.sameLength(as: b) else { return false }
            let screen = a.isScreenshot || b.isScreenshot
            guard aspectClose(a, b, tolerance: screen ? 0.02 : 0.06) else { return false }
            guard abs(a.meanLuma - b.meanLuma) <= (screen ? 0.03 : 0.06) else { return false }
            if a.sharpness > 4, b.sharpness > 4, max(a.sharpness, b.sharpness) / min(a.sharpness, b.sharpness) > 3 { return false }
            let ph = Hash64.distance(a.pHash, b.pHash), dh = Hash64.distance(a.dHash, b.dHash)
            let radius = options.duplicateHashRadius + (relaxed ? 4 : 0)
            guard ph <= (screen ? min(6, radius) : radius), dh <= (screen ? 8 : radius + 6) else { return false }

            let pixels = Double(max(a.width * a.height, 1)) / Double(max(b.width * b.height, 1))
            let converted = abs(log(pixels)) > 0.1 || (!a.format.isEmpty && !b.format.isEmpty && a.format != b.format)
            let loosen: Float = (relaxed && converted) ? 1.3 : 1
            let pixelLimit: Float, printLimit: Float
            if screen {
                pixelLimit = options.screenshotPixelDifference * (converted ? 2.5 : 1)
                printLimit = options.screenshotDistance * (converted ? 2.5 : 1)
            } else if converted {
                pixelLimit = options.convertedPixelDifference * loosen
                printLimit = options.convertedDistance * loosen
            } else {
                pixelLimit = options.sameSizePixelDifference
                printLimit = options.sameSizeDistance
            }
            if let ta = a.thumbnail, let tb = b.thumbnail, Thumbnail.difference(ta, tb) > pixelLimit { return false }
            if let d = fpDistance(i, j) { return d <= printLimit }
            // No feature print: require the hashes to be very close instead.
            return screen ? (ph <= 2 && dh <= 3) : (ph <= 4 && dh <= 6)
        }

        /// Close enough that a detailed comparison could still show they are copies.
        func worthChecking(_ i: Int, _ j: Int) -> Bool {
            let a = items[i], b = items[j]
            let screen = a.isScreenshot || b.isScreenshot
            guard aspectClose(a, b, tolerance: screen ? 0.02 : 0.06), let ta = a.thumbnail, let tb = b.thumbnail,
                  Thumbnail.difference(ta, tb) <= (screen ? 1.5 : 5), let d = fpDistance(i, j) else { return false }
            let resized = max(a.width * a.height, 1) != max(b.width * b.height, 1)
            return d <= (screen ? 0.3 : resized ? 0.75 : 0.45)
        }
        struct Verdict { var match: Bool; var unchecked: PairCandidate? }
        /// The quick comparison, overruled by a close-up one where there is one.
        func judge(_ i: Int, _ j: Int, relaxed: Bool = false) -> Verdict {
            let quick = isDuplicate(i, j, relaxed: relaxed)
            let a = items[i], b = items[j]
            guard a.duration == 0, b.duration == 0, a.thumbnail != nil, b.thumbnail != nil else { return Verdict(match: quick) }
            guard quick || worthChecking(i, j) else { return Verdict(match: false) }
            // The very same pixels need no second look.
            if quick, a.width == b.width, a.height == b.height, a.thumbnail == b.thumbnail, fpDistance(i, j) == 0 { return Verdict(match: true) }
            let pair = PairCandidate(a.id, b.id)
            guard let seen = checks[pair] else { return Verdict(match: quick, unchecked: pair) }
            return Verdict(match: seen.isCopy(screenshot: a.isScreenshot || b.isScreenshot, contrast: min(a.contrast, b.contrast),
                                              strictness: options.closeUpLimit))
        }
        var unchecked = Set<PairCandidate>()

        // 1. Duplicates: candidates from the hash tree, checked on all cores, plus photos sharing an exact capture time.
        let index = HashIndex(items.map(\.pHash), radius: options.duplicateHashRadius)
        var dupSets = UnionFind(n)
        let chunks = max(1, min(64, n / 500))
        var found = [[(i: Int, j: Int, verdict: Verdict)]](repeating: [], count: chunks)
        found.withUnsafeMutableBufferPointer { buffer in
            let out = buffer
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                var local: [(i: Int, j: Int, verdict: Verdict)] = []
                var i = c
                while i < n {
                    for j in index.neighbors(of: i) where j > i {
                        let v = judge(i, j)
                        if v.match || v.unchecked != nil { local.append((i, j, v)) }
                    }
                    i += chunks
                }
                out[c] = local
            }
        }
        progress(0.7)
        func accept(_ i: Int, _ j: Int, _ v: Verdict) {
            if v.match { dupSets.union(i, j) }
            if let pair = v.unchecked { unchecked.insert(pair) }
        }
        for pairs in found { for p in pairs { accept(p.i, p.j, p.verdict) } }

        // Copies that lost their rotation: compare each photo turned by 90 and 180 degrees. Always needs a close look.
        let turned = items.map { $0.duration == 0 && !$0.isScreenshot && $0.contrast > 0.08 ? $0.thumbnail : nil }
        var rotated = [[(Int, Int, Int)]](repeating: [], count: chunks)
        rotated.withUnsafeMutableBufferPointer { buffer in
            let out = buffer
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                var local: [(Int, Int, Int)] = []
                var i = c
                while i < n {
                    defer { i += chunks }
                    guard let mine = turned[i] else { continue }
                    for turns in 1...2 {
                        let t = Thumbnail.turned(mine, quarterTurns: turns)
                        for j in index.neighbors(ofHash: ImageAnalyzer.perceptualHash(t), within: 6) where j != i && (turns == 1 || j > i) {
                            guard let other = turned[j] else { continue }
                            let a = items[i], b = items[j]
                            let fits = turns == 1 ? abs(log(Double(max(a.width, 1)) * Double(max(b.width, 1)) / (Double(max(a.height, 1)) * Double(max(b.height, 1))))) < 0.06
                                                  : aspectClose(a, b, tolerance: 0.06)
                            if fits, Thumbnail.difference(t, other) < 3 { local.append((j, i, turns)) }
                        }
                    }
                }
                out[c] = local
            }
        }
        for (i, j, turns) in rotated.joined() {
            let pair = PairCandidate(items[i].id, items[j].id, turns: turns)
            if let seen = checks[pair] {
                if seen.isCopy(screenshot: false, contrast: min(items[i].contrast, items[j].contrast), strictness: options.closeUpLimit) { dupSets.union(i, j) }
            } else { unchecked.insert(pair) }
        }
        var bySecond: [Int: [Int]] = [:]
        for (i, item) in items.enumerated() {
            if let c = item.created { bySecond[Int(c.timeIntervalSince1970.rounded(.down)), default: []].append(i) }
        }
        for bucket in bySecond.values where bucket.count > 1 && bucket.count <= 40 {
            for x in 0..<bucket.count {
                for y in (x + 1)..<bucket.count {
                    let i = bucket[x], j = bucket[y]
                    // Same capture time is strong evidence: re-check with slightly looser limits (heavily re-encoded copies).
                    accept(i, j, judge(i, j, relaxed: true))
                }
            }
        }
        // Imports with a wrong time zone (common with Google Photos) shift the timestamp by whole hours or
        // 15-minute steps, but keep the minutes and seconds. Same position within a 15-minute cycle and
        // an offset under 15 hours is strong evidence too.
        let cycle = 900
        var byPhase: [Int: [(t: Int, i: Int)]] = [:]
        for (i, item) in items.enumerated() {
            guard let c = item.created else { continue }
            let t = Int(c.timeIntervalSince1970.rounded())
            byPhase[((t % cycle) + cycle) % cycle, default: []].append((t, i))
        }
        for phase in 0..<cycle {
            guard let here = byPhase[phase] else { continue }
            // Allow one second of rounding slop by also pairing with the next phase.
            let candidates = (here + (byPhase[(phase + 1) % cycle] ?? [])).sorted { $0.t < $1.t }
            for x in 0..<candidates.count {
                var y = x + 1
                while y < candidates.count, candidates[y].t - candidates[x].t <= 15 * 3600 + 1 {
                    let dt = candidates[y].t - candidates[x].t
                    let i = candidates[x].i, j = candidates[y].i
                    if dt >= cycle - 1, (dt % cycle <= 1 || dt % cycle >= cycle - 1) { accept(i, j, judge(i, j, relaxed: true)) }
                    y += 1
                }
            }
        }

        // Videos: Photos sometimes hands out a different preview frame for two copies of the same video, so the
        // frame check above misses them. The same file name and the same length (to a tenth of a second), plus the
        // same capture moment (or a loosely similar frame), is a near-certain match. Capture time and length alone
        // are not enough: apps save series of equal-length clips seconds apart.
        let videos = (0..<n).filter { items[$0].duration > 0 && !items[$0].nameStem.isEmpty }
            .sorted { items[$0].duration < items[$1].duration }
        let stems = Dictionary(uniqueKeysWithValues: videos.map { ($0, items[$0].nameStem) })
        for x in 0..<videos.count {
            var y = x + 1
            while y < videos.count, items[videos[y]].duration - items[videos[x]].duration <= 0.15 {
                let i = videos[x], j = videos[y]
                y += 1
                let a = items[i], b = items[j]
                guard stems[i] == stems[j], sameShape(a, b) else { continue }
                if sameMoment(a, b) || (fpDistance(i, j).map { $0 <= 0.8 } ?? false) { dupSets.union(i, j) }
            }
        }

        var dupMembers: [Int: [Int]] = [:]
        for i in 0..<n { dupMembers[dupSets.find(i), default: []].append(i) }
        let dupGroups = dupMembers.values.filter { $0.count > 1 }
        var duplicates: [PhotoCluster] = dupGroups.map { members in
            let spread = members.dropFirst().compactMap { fpDistance(members[0], $0) }.max() ?? 0
            return PhotoCluster(memberIDs: members.map { items[$0].id }, kind: .duplicate, spread: spread)
        }

        // 2. Similar shots: taken within a short window, alike in content. Each cluster stays close to its
        //    first photo so a long event does not chain into one giant group.
        var similar: [PhotoCluster] = []
        if options.findSimilar {
            let timed = (0..<n).filter { items[$0].created != nil && !items[$0].isScreenshot && items[$0].featurePrint != nil }
                .sorted()   // items are already in order of capture time
            var clusterOf = [Int: Int]()          // item -> cluster index
            var clusters: [[Int]] = []
            for (k, i) in timed.enumerated() {
                if k % 500 == 0 { progress(0.7 + 0.3 * Double(k) / Double(max(1, timed.count))) }
                let t = items[i].created!
                var best: (j: Int, d: Float)?
                var back = k - 1
                while back >= 0, k - back <= 40 {
                    let j = timed[back]
                    if t.timeIntervalSince(items[j].created!) > options.similarWindow { break }
                    if let d = fpDistance(i, j), d <= options.similarDistance, aspectClose(items[i], items[j], tolerance: 0.15),
                       d < (best?.d ?? .infinity) { best = (j, d) }
                    back -= 1
                }
                // Every earlier item already has a cluster. Join the best match's cluster if this photo
                // is also close to that cluster's first photo; otherwise start a new one.
                if let best, let c = clusterOf[best.j],
                   let anchorD = fpDistance(i, clusters[c][0]), anchorD <= options.similarDistance * 1.2 {
                    clusters[c].append(i); clusterOf[i] = c
                } else {
                    clusters.append([i]); clusterOf[i] = clusters.count - 1
                }
            }
            // Skip clusters that are just a duplicate group (already shown under Duplicates).
            let dupSignature = Set(dupGroups.map { Set($0) })
            for members in clusters where members.count > 1 && !dupSignature.contains(Set(members)) {
                let spread = members.dropFirst().compactMap { fpDistance(members[0], $0) }.max() ?? 0
                similar.append(PhotoCluster(memberIDs: members.map { items[$0].id }, kind: .similar, spread: spread))
            }
        }
        progress(1)
        duplicates.sort { $0.memberIDs.count == $1.memberIDs.count ? $0.id < $1.id : $0.memberIDs.count > $1.memberIDs.count }
        return GroupingResult(duplicates: duplicates, similar: similar, unchecked: Array(unchecked))
    }
}
