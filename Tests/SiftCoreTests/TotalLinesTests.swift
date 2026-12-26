import XCTest
@testable import SiftCore

final class TotalLinesTests: XCTestCase {
    func testStartsPlainThenShowsEveryLineBeforeRepeating() {
        var deck: [Int] = [], last: Int? = nil, seen: [Int] = []
        for _ in TotalLines.all { last = TotalLines.next(deck: &deck, last: last); seen.append(last!) }
        XCTAssertEqual(TotalLines.all[seen[0]], TotalLines.plain)
        XCTAssertEqual(Set(seen).count, TotalLines.all.count)
    }

    func testNeverTheSameLineTwiceInARow() {
        var deck: [Int] = [], last = TotalLines.next(deck: &deck, last: nil)
        for _ in 0..<2000 {
            let next = TotalLines.next(deck: &deck, last: last)
            XCTAssertNotEqual(next, last)
            last = next
        }
    }

    /// The list can get shorter in a later version.
    func testIgnoresSavedLinesThatNoLongerExist() {
        var deck = [999, -1, 3]
        XCTAssertEqual(TotalLines.next(deck: &deck, last: 5), 3)
        XCTAssertEqual(TotalLines.next(deck: &deck, last: 999), 0)
    }

    func testLinesAreDifferentAndShortEnoughForOneLine() {
        XCTAssertEqual(Set(TotalLines.all).count, TotalLines.all.count)
        XCTAssertTrue(TotalLines.all.allSatisfy { $0.count <= 36 })
    }
}
