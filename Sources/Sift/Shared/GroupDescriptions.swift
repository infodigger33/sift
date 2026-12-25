import Foundation
import SiftCore

/// Something that sets one copy apart from the others in its group. `good` = a sign of the original.
struct CopyFact {
    let text: String
    var symbol: String? = nil
    let good: Bool
    let help: String
}

extension AppModel {
    /// What sets this copy apart from the others in its duplicate group.
    func copyFacts(_ id: String, in cluster: PhotoCluster) -> [CopyFact] {
        let me = copyInfo(id)
        let others = cluster.memberIDs.filter { $0 != id }.map(copyInfo)
        var out: [CopyFact] = []
        if !me.format.isEmpty {
            out.append(CopyFact(text: me.format, good: me.isCameraFormat,
                                help: me.isCameraFormat ? "The format an iPhone camera saves in." : "Re-saved copies from other services are usually JPEG."))
        }
        if me.isLivePhoto {
            out.append(CopyFact(text: "Live", symbol: "livephoto", good: true, help: "Live Photos come straight from an iPhone camera."))
        }
        if me.hasAdjustments {
            out.append(CopyFact(text: "Edited", symbol: "slider.horizontal.3", good: true, help: "You edited this copy in Photos."))
        }
        if me.hasLocation {
            out.append(CopyFact(text: "Location", symbol: "location.fill", good: true, help: "This copy has a location."))
        } else if others.contains(where: \.hasLocation) {
            out.append(CopyFact(text: "No location", symbol: "location.slash", good: false, help: "Another copy has a location and this one doesn't."))
        }
        if let best = others.map(\.pixelCount).max(), Double(me.pixelCount) < Double(best) * 0.97 {
            out.append(CopyFact(text: "Smaller", symbol: "arrow.down.right.and.arrow.up.left", good: false, help: "Lower resolution than another copy."))
        }
        if let mine = me.created, let earliest = others.compactMap(\.created).min(), mine.timeIntervalSince(earliest) > 86_400 {
            out.append(CopyFact(text: "\(Format.gap(mine.timeIntervalSince(earliest))) later", symbol: "calendar", good: false,
                                help: "Dated well after another copy. Copies often get the date they were imported."))
        }
        if me.looksLikeCopyName {
            out.append(CopyFact(text: "Copy name", good: false, help: "File name looks like a download or export copy: \(me.filename)"))
        }
        return out
    }

    /// Labels under a photo in a group: how a copy compares, or what went wrong in a shot of a series.
    func facts(_ id: String, in cluster: PhotoCluster) -> [CopyFact] {
        guard cluster.kind == .similar else { return copyFacts(id, in: cluster) }
        var out: [CopyFact] = []
        if let blur = record(id)?.blur, blur.smear >= 0.45 {
            out.append(CopyFact(text: "Blurry", symbol: "drop.halffull", good: false, help: "This shot is shaky or out of focus."))
        }
        let best = cluster.memberIDs.compactMap { shots[$0].flatMap(SeriesRanker.leastOpenEyes) }.max() ?? 0
        if best > 0.16, let mine = shots[id].flatMap(SeriesRanker.leastOpenEyes), mine / best < 0.5 {
            out.append(CopyFact(text: "Eyes closed", symbol: "eye.slash", good: false, help: "Someone seems to be blinking here."))
        }
        if item(id)?.hasAdjustments == true {
            out.append(CopyFact(text: "Edited", symbol: "slider.horizontal.3", good: true, help: "You edited this photo in Photos."))
        }
        return out
    }

    /// One line on what Sift suggests keeping in a group, and why.
    func keepSummary(_ cluster: PhotoCluster) -> String {
        let keep = picks[cluster.id] ?? []
        guard let first = keep.first else { return "" }
        let copies = cluster.kind == .duplicate
        if isKeeperOverridden(cluster) {
            return keep.count == 1 ? "Keeping the \(copies ? "copy" : "one") you chose." : "Keeping the \(keep.count) you chose."
        }
        if first.reason == Self.identicalReason { return "These copies are identical, so either one is fine to keep." }
        if keep.count == 1 { return "Keeping the \(copies ? "copy" : "one") outlined in green because \(first.reason)." }
        return "Keeping \(keep.count) outlined in green. The first because \(first.reason); the \(keep.count == 2 ? "other shows" : "others show") a different moment."
    }

    /// Members with the ones to keep first, the rest by date.
    func arranged(_ cluster: PhotoCluster) -> [String] {
        let keep = keepers(in: cluster), kept = Set(keep)
        return keep + cluster.memberIDs.filter { !kept.contains($0) }.sorted {
            let a = item($0)?.created ?? .distantPast, b = item($1)?.created ?? .distantPast
            return a == b ? $0 < $1 : a < b
        }
    }

    /// "3 photos · over 40 seconds · 12 MB"
    func groupSubtitle(_ cluster: PhotoCluster) -> String {
        var parts = [describe(cluster.memberIDs)]
        if cluster.kind == .similar {
            let times = cluster.memberIDs.compactMap { item($0)?.created }
            if let a = times.min(), let b = times.max(), b.timeIntervalSince(a) >= 1 { parts.append("over " + Format.duration(b.timeIntervalSince(a))) }
        }
        parts.append(Format.bytes(bytes(of: cluster.memberIDs)))
        return parts.joined(separator: " · ")
    }

    /// A video group whose preview frames don't look alike: it was matched by file name, length and capture time.
    func matchedByNameAndLength(_ cluster: PhotoCluster) -> Bool {
        cluster.kind == .duplicate && cluster.spread > 0.6 && cluster.memberIDs.allSatisfy { item($0)?.isVideo == true }
    }

    /// The earliest date in a group, as its title.
    func groupTitle(_ ids: [String]) -> String {
        guard let first = ids.compactMap({ item($0)?.created }).min() else { return "Unknown date" }
        return first.formatted(date: .abbreviated, time: .shortened)
    }

    /// "5 h" when member dates differ by whole time-zone steps (15 min) of at least an hour.
    func timeZoneShift(_ ids: [String]) -> String? {
        let times = ids.compactMap { item($0)?.created?.timeIntervalSince1970.rounded() }
        guard let lo = times.min(), let hi = times.max() else { return nil }
        let dt = Int(hi - lo)
        guard dt >= 3600, dt <= 15 * 3600 + 1, dt % 900 <= 1 || dt % 900 >= 899 else { return nil }
        let minutes = Int((Double(dt) / 60).rounded())
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
