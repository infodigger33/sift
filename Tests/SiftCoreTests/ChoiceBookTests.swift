import XCTest
@testable import SiftCore

final class ChoiceBookTests: XCTestCase {
    private func t(_ s: Double) -> Date { Date(timeIntervalSinceReferenceDate: s) }
    private func book(_ device: String) -> ChoiceBook { ChoiceBook(device: device, name: device == "m" ? "Mac" : "iPhone") }
    private func group(_ ids: String..., kind: ClusterKind = .duplicate) -> PhotoCluster { PhotoCluster(memberIDs: ids, kind: kind, spread: 0) }

    func testNotDuplicatesOnTheMacHidesTheGroupOnThePhone() {
        var mac = book("m")
        mac.notDuplicates[GroupKey(group("v3", "v1", "v2"))] = t(1)
        let onPhone = mac.renamed(["v1": "p-9", "v2": "p-2", "v3": "p-5"])
        let hidden = HiddenGroups(MergedChoices([onPhone, book("p")]).notDuplicates)
        XCTAssertTrue(hidden.contains(group("p-5", "p-9", "p-2")))
        XCTAssertTrue(hidden.contains(group("p-5", "p-9")), "part of the group")
        XCTAssertFalse(hidden.contains(group("p-5", "p-9", "p-2", "new")), "a new photo joined, so it's worth another look")
        XCTAssertFalse(hidden.contains(group("p-5", "p-9", kind: .similar)))
    }

    func testGroupStaysHiddenWhenOneOfItsPhotosIsMissingHere() {
        var mac = book("m")
        mac.notDuplicates[GroupKey(group("a", "b", "c"))] = t(1)
        mac.notDuplicates[GroupKey(group("x", "y"))] = t(1)
        let here = mac.renamed(["a": "A", "b": "B", "x": "X"])
        XCTAssertEqual(Set(here.notDuplicates.keys), [GroupKey(group("A", "B"))])
    }

    func testTheLatestMarkCounts() {
        var mac = book("m"), phone = book("p")
        mac.marks = ["a": Dated(true, t(1)), "b": Dated(true, t(5))]
        phone.marks = ["a": Dated(false, t(2)), "b": Dated(false, t(4))]
        for order in [[mac, phone], [phone, mac]] {
            let merged = MergedChoices(order)
            XCTAssertEqual(merged.marks["a"]?.on, false)
            XCTAssertEqual(merged.marks["b"]?.on, true)
            XCTAssertEqual(merged.marks["b"]?.device, "m")
        }
    }

    func testATieIsNeverMarked() {
        var mac = book("m"), phone = book("p")
        mac.marks = ["a": Dated(true, t(1)), "b": Dated(false, t(1))]
        phone.marks = ["a": Dated(false, t(1)), "b": Dated(true, t(1))]
        let merged = MergedChoices([mac, phone])
        XCTAssertEqual(merged.marks["a"]?.on, false)
        XCTAssertEqual(merged.marks["b"]?.on, false)
    }

    /// Settling a group writes down the kept photo too, so the last device to settle it decides about all of it.
    func testKeepingDifferentCopiesOnTwoDevicesNeverMarksBoth() {
        var mac = book("m"), phone = book("p")
        mac.marks = ["a": Dated(false, t(1)), "b": Dated(true, t(1))]
        phone.marks = ["a": Dated(true, t(2)), "b": Dated(false, t(2))]
        let marked = MergedChoices([mac, phone]).marks.filter(\.value.on).keys
        XCTAssertEqual(Array(marked), ["a"])
    }

    func testNoticesAGroupMarkedPieceByPieceOnTwoDevices() {
        let by = ["a": "m", "b": "p", "c": "m", "d": "m"]
        func check(_ ids: [String], _ marked: Set<String>) -> Bool { MergedChoices.markedBetweenDevices(ids, marked: marked) { by[$0]! } }
        XCTAssertTrue(check(["a", "b"], ["a", "b"]))
        XCTAssertFalse(check(["a", "b"], ["a"]))
        XCTAssertFalse(check(["c", "d"], ["c", "d"]), "one device marked all of it, on purpose")
    }

    func testShowingHiddenItemsAgainWorksEverywhereButNotForLaterOnes() {
        var mac = book("m"), phone = book("p")
        mac.notJunk = ["a": t(1), "b": t(9)]
        mac.notDuplicates = [GroupKey(group("a", "b")): t(2), GroupKey(group("c", "d")): t(8)]
        phone.shownAgain = t(5)
        let merged = MergedChoices([mac, phone])
        XCTAssertEqual(merged.notJunk, ["b"])
        XCTAssertEqual(merged.notDuplicates, [GroupKey(group("c", "d"))])
    }

    func testKeptCopiesFollowTheLatestChoiceAndCanGoBackToTheSuggestion() {
        var mac = book("m"), phone = book("p")
        let ab = GroupKey(group("a", "b")), cd = GroupKey(group("c", "d"))
        mac.keeps = [ab: Dated(["a"], t(1)), cd: Dated(["c"], t(1))]
        phone.keeps = [ab: Dated(["b"], t(2)), cd: Dated([], t(2))]
        XCTAssertEqual(MergedChoices([phone, mac]).keeps, [ab: ["b"]])
    }

    func testAKeptCopyIsLeftOutUnlessTheWholeGroupIsKnownHere() {
        var mac = book("m")
        mac.keeps = [GroupKey(group("a", "b")): Dated(["a"], t(1))]
        XCTAssertTrue(mac.renamed(["a": "A"]).keeps.isEmpty)
        XCTAssertEqual(mac.renamed(["a": "Z", "b": "B"]).keeps, [GroupKey(group("B", "Z")): Dated(["Z"], t(1))])
    }

    func testClusterIDsAndFilesSurviveARoundTrip() throws {
        let cluster = group("B1/L0/001", "A2/L0/001", kind: .similar)
        XCTAssertEqual(GroupKey(clusterID: cluster.id)?.clusterID, cluster.id)
        XCTAssertNil(GroupKey(clusterID: "nonsense"))
        var mac = book("m")
        mac.marks = ["a": Dated(true, t(1.123456))]; mac.notJunk = ["b": t(2)]; mac.shownAgain = t(3)
        mac.notDuplicates = [GroupKey(cluster): t(4)]; mac.keeps = [GroupKey(cluster): Dated(["A2/L0/001"], t(5))]
        XCTAssertEqual(try JSONDecoder().decode(ChoiceBook.self, from: JSONEncoder().encode(mac)), mac)
        XCTAssertEqual(mac.latest, t(5))
        XCTAssertEqual(mac.photos, ["a", "b", "B1/L0/001", "A2/L0/001"])
    }

    /// Whatever two devices do, and in whatever order they hear about it, they agree in the end.
    func testDevicesAlwaysAgree() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var books = [book("m"), book("p"), book("q")]
            for _ in 0..<40 {
                let i = Int.random(in: 0..<3, using: &rng), id = String(Int.random(in: 0..<8, using: &rng))
                books[i].marks[id] = Dated(Bool.random(using: &rng), t(Double(Int.random(in: 0..<10, using: &rng))))
            }
            let one = MergedChoices(books).marks, two = MergedChoices(books.reversed()).marks
            XCTAssertEqual(one, two)
            for (id, mark) in one where mark.on {
                let newest = books.compactMap { $0.marks[id] }.max { $0.date < $1.date }!
                XCTAssertFalse(books.contains { $0.marks[id]?.date == newest.date && $0.marks[id]?.value == false })
            }
        }
    }
}
