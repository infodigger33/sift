import Foundation

/// How Sift picks which copy in a duplicate group to keep.
public enum KeepRule: String, Codable, CaseIterable, Identifiable, Sendable {
    case original, largest, oldest
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .original: return "The original (recommended)"
        case .largest: return "The largest file"
        case .oldest: return "The one with the earliest date"
        }
    }

    public var explanation: String {
        switch self {
        case .original: return "Prefers what your iPhone made: full resolution, Live Photo, HEIC format, location and the earliest date. Re-saved copies (like Google Photos downloads) usually lose some of these. File size only breaks ties, because a re-saved JPEG is often bigger than the HEIC original."
        case .largest: return "Prefers the highest resolution, then the biggest file."
        case .oldest: return "Prefers the earliest capture date. Copies with lost dates often show the day they were imported."
        }
    }
}

/// Facts about one copy that matter when choosing which to keep.
public struct CopyInfo: Sendable {
    public var id: String
    public var isFavorite: Bool
    public var hasAdjustments: Bool
    public var isLivePhoto: Bool
    public var format: String          // "HEIC", "JPEG", "PNG", …
    public var pixelCount: Int
    public var fileSize: Int64
    public var hasLocation: Bool
    public var created: Date?
    public var filename: String

    public init(id: String, isFavorite: Bool = false, hasAdjustments: Bool = false, isLivePhoto: Bool = false,
                format: String = "", pixelCount: Int = 0, fileSize: Int64 = 0, hasLocation: Bool = false,
                created: Date? = nil, filename: String = "") {
        self.id = id; self.isFavorite = isFavorite; self.hasAdjustments = hasAdjustments; self.isLivePhoto = isLivePhoto
        self.format = format; self.pixelCount = pixelCount; self.fileSize = fileSize; self.hasLocation = hasLocation
        self.created = created; self.filename = filename
    }

    /// HEIC/HEIF is what an iPhone camera writes; other services re-save as JPEG.
    /// iPhone cameras save HEIC/HEIF photos and MOV videos. Other services re-save as JPEG or MP4.
    public var isCameraFormat: Bool { ["HEIC", "HEIF", "DNG", "MOV"].contains(format) }

    /// Names like "IMG_1234(1).jpg", "IMG_1234-edited.jpg" or "IMG_1234~2.jpg" come from exports and re-downloads.
    public var looksLikeCopyName: Bool {
        let stem = (filename as NSString).deletingPathExtension.lowercased()
        return stem.range(of: #"\(\d+\)$|-edited$|~\d+$|-copy$| copy$"#, options: .regularExpression) != nil
    }
}

public enum KeeperRanker {
    /// One test that can decide between two copies. `reason` describes the winner.
    struct Test {
        let reason: String
        let tag: String
        let decide: (CopyInfo, CopyInfo) -> Bool?   // true: a wins, false: b wins, nil: no difference
    }

    static let favorite = Test(reason: "it's a favorite", tag: "Favorite") { a, b in a.isFavorite == b.isFavorite ? nil : a.isFavorite }
    static let edited = Test(reason: "you edited it in Photos", tag: "Edited") { a, b in a.hasAdjustments == b.hasAdjustments ? nil : a.hasAdjustments }
    static let resolution = Test(reason: "it has the higher resolution", tag: "Highest resolution") { a, b in
        let hi = max(a.pixelCount, b.pixelCount), lo = min(a.pixelCount, b.pixelCount)
        return hi > 0 && Double(lo) < Double(hi) * 0.97 ? a.pixelCount > b.pixelCount : nil
    }
    static let anyResolution = Test(reason: "it has the higher resolution", tag: "Highest resolution") { a, b in a.pixelCount == b.pixelCount ? nil : a.pixelCount > b.pixelCount }
    static let live = Test(reason: "it's a Live Photo", tag: "Live") { a, b in a.isLivePhoto == b.isLivePhoto ? nil : a.isLivePhoto }
    static let format = Test(reason: "it's in the iPhone camera's original format", tag: "Camera format") { a, b in
        a.isCameraFormat == b.isCameraFormat ? nil : a.isCameraFormat
    }
    static let location = Test(reason: "it has a location", tag: "Location") { a, b in a.hasLocation == b.hasLocation ? nil : a.hasLocation }
    /// Dates more than a day apart: the later one usually got its import date.
    static let earlierDay = Test(reason: "it has the earlier date (copies often get their import date)", tag: "Earlier date") { a, b in
        guard let x = a.created, let y = b.created, abs(x.timeIntervalSince(y)) > 86_400 else { return nil }
        return x < y
    }
    static let earlier = Test(reason: "it has the earlier date", tag: "Earlier date") { a, b in
        guard let x = a.created, let y = b.created, x != y else { return a.created == nil && b.created == nil ? nil : a.created != nil }
        return x < y
    }
    static let name = Test(reason: "its file name isn't a copy's name", tag: "Original name") { a, b in
        a.looksLikeCopyName == b.looksLikeCopyName ? nil : !a.looksLikeCopyName
    }
    static let size = Test(reason: "it's the bigger file", tag: "Bigger file") { a, b in a.fileSize == b.fileSize ? nil : a.fileSize > b.fileSize }
    /// A clearly bigger file (over 5%) is less compressed. Tiny differences say nothing.
    static let clearlyBigger = Test(reason: "it's the bigger, less compressed file", tag: "Bigger file") { a, b in
        let hi = max(a.fileSize, b.fileSize), lo = min(a.fileSize, b.fileSize)
        return hi > 0 && Double(lo) < Double(hi) * 0.95 ? a.fileSize > b.fileSize : nil
    }
    static let earlierCopy = Test(reason: "it was saved first", tag: "Earlier date") { a, b in
        guard let x = a.created, let y = b.created, x != y else { return nil }
        return x < y
    }

    static func tests(for rule: KeepRule) -> [Test] {
        switch rule {
        case .original: return [favorite, edited, resolution, live, format, location, earlierDay, name, clearlyBigger, earlierCopy, size]
        case .largest: return [favorite, edited, anyResolution, size, live, format, location, earlier]
        case .oldest: return [favorite, edited, earlier, resolution, live, format, location, name, size]
        }
    }

    /// The reason in a word or two, for a tag.
    public static func tag(for reason: String) -> String? {
        KeepRule.allCases.lazy.flatMap(tests).first { $0.reason == reason }?.tag
    }

    /// Whether `a` should be kept over `b`, and the deciding reason.
    public static func compare(_ a: CopyInfo, _ b: CopyInfo, rule: KeepRule) -> (aWins: Bool, reason: String?) {
        for test in tests(for: rule) {
            if let result = test.decide(a, b) { return (result, test.reason) }
        }
        return (a.id < b.id, nil)
    }

    /// The copy to keep, and why it beat the closest other copy.
    public static func best(_ copies: [CopyInfo], rule: KeepRule) -> (id: String, reason: String?)? {
        guard var winner = copies.first else { return nil }
        for c in copies.dropFirst() where !compare(winner, c, rule: rule).aWins { winner = c }
        // The reason that separates the winner from the copy it beat by the slimmest margin (latest deciding test).
        let order = tests(for: rule).map(\.reason)
        let reasons = copies.filter { $0.id != winner.id }.compactMap { compare(winner, $0, rule: rule).reason }
        let reason = reasons.max { (order.firstIndex(of: $0) ?? 0) < (order.firstIndex(of: $1) ?? 0) }
        return (winner.id, reason)
    }
}
