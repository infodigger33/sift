import Foundation
import SiftCore

/// The line under the total. A different one each time you open Sift.
@MainActor
@Observable
final class TotalLine {
    static let shared = TotalLine()
    private(set) var text = TotalLines.plain
    @ObservationIgnored private var changed = Date.distantPast

    private init() { change() }

    func change() {
        let saved = UserDefaults.standard
        var deck = saved.array(forKey: "totalLineDeck") as? [Int] ?? []
        let next = TotalLines.next(deck: &deck, last: saved.object(forKey: "totalLine") as? Int)
        saved.set(deck, forKey: "totalLineDeck"); saved.set(next, forKey: "totalLine")
        text = TotalLines.all[next]
        changed = .now
    }

    /// For the Mac, where Sift can stay open for days.
    func changeIfAwayAWhile() { if changed.timeIntervalSinceNow < -3600 { change() } }
}
