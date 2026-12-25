import Foundation

/// One shot of a series, with everything that helps decide which to keep.
public struct SeriesShot: Sendable {
    public var id: String
    public var created: Date?
    public var isFavorite: Bool
    public var isEdited: Bool
    /// Apple's rating, -1 ... 1.
    public var aesthetics: Float?
    public var blur: BlurMeasure?
    public var quality: ShotQuality?
    public var meanLuma: Float
    public var brightFraction: Float
    public var featurePrint: [Float]?
    /// Copies of the same picture share a number, so a series never keeps two of them.
    public var copyGroup: Int?

    public init(id: String, created: Date? = nil, isFavorite: Bool = false, isEdited: Bool = false, aesthetics: Float? = nil,
                blur: BlurMeasure? = nil, quality: ShotQuality? = nil, meanLuma: Float = 0.5, brightFraction: Float = 0,
                featurePrint: [Float]? = nil, copyGroup: Int? = nil) {
        self.id = id; self.created = created; self.isFavorite = isFavorite; self.isEdited = isEdited; self.aesthetics = aesthetics
        self.blur = blur; self.quality = quality; self.meanLuma = meanLuma; self.brightFraction = brightFraction
        self.featurePrint = featurePrint; self.copyGroup = copyGroup
    }
}

/// A shot worth keeping, and why.
public struct SeriesPick: Sendable, Equatable {
    public var id: String
    public var reason: String
    public init(id: String, reason: String) { self.id = id; self.reason = reason }
}

/// Picks the best photo of a series, or several when a long series holds different good moments.
public enum SeriesRanker {
    enum Part: Int, CaseIterable { case rating, sharp, faces, eyes, light }

    /// Points per part. Each part compares a shot with the rest of its own series, so a dim party series
    /// isn't judged against a sunny one.
    static func points(_ shots: [SeriesShot]) -> [[Part: Float]] {
        func clamp(_ x: Float) -> Float { min(1, max(0, x)) }
        // Detail depends on the subject, so it is compared within the series, on a log scale (4x less detail = 0).
        let detail = shots.map { s -> Float? in
            guard let q = s.quality else { return nil }
            let faces = mainFaces(q)
            return faces.isEmpty ? q.sharpness : faces.map(\.sharpness).reduce(0, +) / Float(faces.count)
        }
        let topDetail = detail.compactMap { $0 }.max() ?? 0
        let topEyes = shots.compactMap { $0.quality.flatMap { eyes(mainFaces($0)) } }.max()
        // Someone looking away or cut off shows up as a missing face.
        let faceCounts = shots.compactMap { $0.quality.map { mainFaces($0).count } }.sorted()
        let usualFaces = faceCounts.isEmpty ? 0 : faceCounts[faceCounts.count / 2]
        return shots.enumerated().map { i, s in
            var p: [Part: Float] = [:]
            if let a = s.aesthetics { p[.rating] = clamp((a + 1) / 2) * 0.9 }
            var sharp: Float?
            if let d = detail[i], topDetail > 0 { sharp = clamp(1 + log2(max(d, 0.01) / topDetail) / 2) }
            if let b = s.blur { sharp = (sharp ?? 1) * (1 - 0.7 * clamp((b.smear - 0.3) / 0.25)) }
            if let sharp { p[.sharp] = sharp * 0.4 }
            if usualFaces > 0, let q = s.quality {
                let faces = mainFaces(q)
                let mean = faces.isEmpty ? 0 : faces.map(\.quality).reduce(0, +) / Float(faces.count)
                p[.faces] = (mean + (faces.count < usualFaces ? -0.3 : 0)) * 0.45
                if let topEyes, topEyes > 0.16, let mine = eyes(faces) { p[.eyes] = -0.35 * clamp((0.62 - mine / topEyes) / 0.25) }
            }
            // Far too dark, or large blown-out areas.
            p[.light] = -0.25 * max(clamp((0.12 - s.meanLuma) / 0.1), clamp((s.brightFraction - 0.25) / 0.4))
            return p
        }
    }

    /// The people the photo is about: faces at least a quarter the size of the biggest one.
    static func mainFaces(_ q: ShotQuality) -> [FaceInfo] {
        guard let biggest = q.faces.first?.area else { return [] }
        return q.faces.filter { $0.area >= biggest * 0.25 }
    }

    /// The least open eyes among the main faces: one blinking person spoils a group photo.
    static func eyes(_ faces: [FaceInfo]) -> Float? { faces.compactMap(\.eyeOpenness).min() }

    /// How open the most closed eyes among the main people are, or nil when no eyes are visible.
    public static func leastOpenEyes(_ q: ShotQuality) -> Float? { eyes(mainFaces(q)) }

    public static func maximumPicks(_ count: Int) -> Int {
        switch count { case ..<4: return 1; case ..<8: return 2; case ..<15: return 3; case ..<30: return 4; default: return 5 }
    }

    /// The shots to keep, best first. Never empty for a non-empty series.
    public static func picks(_ shots: [SeriesShot], several: Bool = true) -> [SeriesPick] {
        guard !shots.isEmpty else { return [] }
        let parts = points(shots)
        let totals = parts.map { $0.values.reduce(0, +) }
        // Your own choices come first: favourites, then photos you edited.
        func rank(_ i: Int) -> (Int, Float) { (shots[i].isFavorite ? 2 : shots[i].isEdited ? 1 : 0, totals[i]) }
        let order = shots.indices.sorted { a, b in
            let x = rank(a), y = rank(b)
            if x.0 != y.0 { return x.0 > y.0 }
            return x.1 == y.1 ? shots[a].id < shots[b].id : x.1 > y.1
        }
        let best = order[0]
        var chosen = [best]
        if several {
            let limit = maximumPicks(shots.count)
            let bestTotal = totals.max() ?? 0
            for i in order.dropFirst() {
                if shots[i].copyGroup != nil, chosen.contains(where: { shots[$0].copyGroup == shots[i].copyGroup }) { continue }
                if shots[i].isFavorite { chosen.append(i); continue }
                guard chosen.count < limit else { continue }
                // Nearly as good as the best, not spoiled, and clearly another moment.
                guard totals[i] >= bestTotal - 0.12, (parts[i][.eyes] ?? 0) > -0.12, (shots[i].blur?.smear ?? 0) < 0.45 else { continue }
                if chosen.allSatisfy({ isDifferent(shots[$0], shots[i]) }) { chosen.append(i) }
            }
        }
        return chosen.enumerated().map { n, i in
            if shots[i].isFavorite { return SeriesPick(id: shots[i].id, reason: "it's a favorite") }
            // Only worth saying when it sets this one apart.
            if shots[i].isEdited && i == best && !shots.allSatisfy(\.isEdited) { return SeriesPick(id: shots[i].id, reason: "you edited it in Photos") }
            return SeriesPick(id: shots[i].id, reason: n == 0 ? reason(i, parts, shots) : "it's a different moment that turned out well")
        }
    }

    /// Another pose or framing, not just the next frame.
    static func isDifferent(_ a: SeriesShot, _ b: SeriesShot) -> Bool {
        guard let x = a.featurePrint, let y = b.featurePrint else { return false }
        let apart = a.created.flatMap { s in b.created.map { abs($0.timeIntervalSince(s)) } } ?? 0
        return ImageAnalyzer.distance(x, y) > (apart >= 10 ? 0.3 : 0.36)
    }

    /// A pick's reason in a word or two, for a tag.
    public static func tag(for reason: String) -> String? {
        switch reason {
        case "it's a favorite": return "Favorite"
        case "you edited it in Photos": return "Edited"
        case "it has the best framing and light": return "Best framing"
        case "it's the sharpest": return "Sharpest"
        case "the faces look best": return "Best faces"
        case "everyone's eyes are open": return "Eyes open"
        case "it has the best exposure": return "Best exposure"
        case "it's slightly better all round": return "Best overall"
        case "it's a different moment that turned out well": return "Different moment"
        default: return nil
        }
    }

    /// What sets the winner apart from the average of the others most.
    static func reason(_ winner: Int, _ parts: [[Part: Float]], _ shots: [SeriesShot]) -> String {
        guard shots.count > 1 else { return "it's the only one" }
        var lead: (part: Part, by: Float)?
        for part in Part.allCases {
            guard let mine = parts[winner][part] else { continue }
            let others = parts.indices.filter { $0 != winner }.compactMap { parts[$0][part] }
            guard !others.isEmpty else { continue }
            let by = mine - others.reduce(0, +) / Float(others.count)
            if by > (lead?.by ?? 0.015) { lead = (part, by) }
        }
        switch lead?.part {
        case .rating: return "it has the best framing and light"
        case .sharp: return "it's the sharpest"
        case .faces: return "the faces look best"
        case .eyes: return "everyone's eyes are open"
        case .light: return "it has the best exposure"
        case nil: return "it's slightly better all round"
        }
    }
}
