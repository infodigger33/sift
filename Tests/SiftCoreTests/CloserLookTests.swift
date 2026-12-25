import XCTest
import CoreGraphics
@testable import SiftCore

/// Close-up comparison, rotated copies, blur and accidental shots.
final class CloserLookTests: XCTestCase {
    /// `image` turned counter-clockwise by quarter turns.
    func turned(_ image: CGImage, _ turns: Int) -> CGImage {
        let odd = turns % 2 == 1, w = odd ? image.height : image.width, h = odd ? image.width : image.height
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        ctx.rotate(by: CGFloat(turns) * .pi / 2)
        ctx.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2, width: CGFloat(image.width), height: CGFloat(image.height)))
        return ctx.makeImage()!
    }

    /// `image` with a small box painted on, like a changed clock in a screenshot.
    func edited(_ image: CGImage, box: CGRect) -> CGImage {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // Black on white, like a digit, so it differs from whatever is behind it.
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(box)
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(box.insetBy(dx: box.width * 0.3, dy: box.height * 0.2))
        return ctx.makeImage()!
    }

    /// Smears an image along x by averaging shifted copies.
    func shaken(_ image: CGImage, by pixels: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for i in 0..<pixels {
            ctx.setAlpha(1 / CGFloat(i + 1))
            ctx.draw(image, in: CGRect(x: i - pixels / 2, y: 0, width: image.width, height: image.height))
        }
        return ctx.makeImage()!
    }

    func testCopyLooksTheSameUpClose() {
        let a = Fixture.scene(seed: 1, width: 1200, height: 900)
        XCTAssertTrue(PairCheck.compare(a, Fixture.resized(a, width: 800, height: 600))!.isCopy(screenshot: false, contrast: 0.3, strictness: 9))
        XCTAssertEqual(PairCheck.compare(a, a)!.worst, 0)
    }

    func testSmallChangeShowsUpClose() {
        let a = Fixture.scene(seed: 1, width: 1200, height: 900)
        let b = edited(a, box: CGRect(x: 60, y: 60, width: 160, height: 60))
        let d = PairCheck.compare(a, b)!
        XCTAssertLessThan(d.mean, 3, "too small to notice on average")
        XCTAssertFalse(d.isCopy(screenshot: false, contrast: 0.3, strictness: 9), "\(d)")
    }

    func testChangedClockMakesAScreenshotDifferent() {
        let a = Fixture.scene(seed: 2, width: 1200, height: 2400)
        let d = PairCheck.compare(a, edited(a, box: CGRect(x: 100, y: 2300, width: 90, height: 40)))!
        XCTAssertLessThan(d.worst, 5, "too small for the worst 1%")
        XCTAssertFalse(d.isCopy(screenshot: true, contrast: 0.3, strictness: 9), "\(d)")
    }

    func testGroupsDoNotDependOnInputOrder() {
        // Bursts within the same second whose pictures drift, right around the limit for one series.
        var seed: UInt64 = 7
        func random() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let items = (0..<400).map { i -> GroupingItem in
            let print = (0..<16).map { _ in random() * 0.35 }
            return GroupingItem(id: "p\(i)", created: start.addingTimeInterval(Double(i / 8) * 40), width: 3000, height: 4000,
                                pHash: UInt64(i) &* 0x9E3779B97F4A7C15, dHash: UInt64(i) &* 0xC2B2AE3D27D4EB4F,
                                featurePrint: print, thumbnail: nil, meanLuma: 0.5, sharpness: 20, isScreenshot: false)
        }
        func groups(_ items: [GroupingItem]) -> Set<String> {
            let r = Grouper.group(items)
            return Set((r.duplicates + r.similar).map(\.id))
        }
        let expected = groups(items)
        XCTAssertGreaterThan(expected.count, 5)
        for _ in 0..<4 { XCTAssertEqual(groups(items.shuffled()), expected) }
    }

    func testEditedIsNoReasonWhenAllAreEdited() {
        let some = [SeriesShot(id: "a", isEdited: true, aesthetics: 0.1), SeriesShot(id: "b", aesthetics: 0.6)]
        XCTAssertEqual(SeriesRanker.picks(some).first?.reason, "you edited it in Photos")
        let all = [SeriesShot(id: "a", isEdited: true, aesthetics: 0.1), SeriesShot(id: "b", isEdited: true, aesthetics: 0.6)]
        XCTAssertEqual(SeriesRanker.picks(all).first, SeriesPick(id: "b", reason: "it has the best framing and light"))
    }

    func testUpsideDownPairIsTheSameEitherWay() {
        XCTAssertEqual(PairCandidate("a", "b", turns: 2), PairCandidate("b", "a", turns: 2))
        XCTAssertNotEqual(PairCandidate("a", "b", turns: 1), PairCandidate("b", "a", turns: 1))
    }

    func testNearlyBlackPicturesMustMatchClosely() {
        let d = PairDifference(mean: 0.5, worst: 4, changed: 0)
        XCTAssertTrue(d.isCopy(screenshot: false, contrast: 0.2, strictness: 9))
        XCTAssertFalse(d.isCopy(screenshot: false, contrast: 0.02, strictness: 9))
    }

    func testRotationConventionsAgree() {
        let a = Fixture.scene(seed: 5, width: 800, height: 600)
        for turns in 1...3 {
            let t = turned(a, turns)
            // `t` was turned by `turns`; turning it by the rest of the circle lines it up again.
            XCTAssertLessThan(PairCheck.compare(a, t, quarterTurns: 4 - turns)!.worst, 9, "\(turns) turns")
            let (_, small) = ImageAnalyzer.measure(a)!, (_, other) = ImageAnalyzer.measure(t)!
            XCTAssertLessThan(Thumbnail.difference(Thumbnail.turned(small, quarterTurns: turns), other), 2, "\(turns) turns")
        }
    }

    func testRotatedCopyIsFoundAfterACloseLook() {
        let a = Fixture.scene(seed: 5, width: 800, height: 600)
        for turns in 1...3 {
            let b = turned(a, turns)
            let items = [Fixture.item("a", a, vision: false), Fixture.item("b", b, vision: false)]
            let first = Grouper.group(items)
            XCTAssertTrue(first.duplicates.isEmpty, "needs a close look first")
            XCTAssertEqual(first.unchecked.count, 1, "\(turns) turns")
            guard let pair = first.unchecked.first else { continue }
            let images = ["a": a, "b": b]
            let checks = [pair: PairCheck.compare(images[pair.a]!, images[pair.b]!, quarterTurns: pair.turns)!]
            XCTAssertEqual(Grouper.group(items, checks: checks).duplicates.count, 1, "\(turns) turns")
        }
    }

    func testCloseLookOverrulesTheQuickOne() {
        let a = Fixture.scene(seed: 1), b = Fixture.resized(a, width: 480, height: 360)
        let items = [Fixture.item("a", a), Fixture.item("b", b)]
        XCTAssertEqual(Grouper.group(items).duplicates.count, 1)
        let different = [PairCandidate("a", "b"): PairDifference(mean: 2, worst: 40, changed: 0.1)]
        let r = Grouper.group(items, checks: different)
        XCTAssertTrue(r.duplicates.isEmpty)
        XCTAssertTrue(r.unchecked.isEmpty)
    }

    func testPairOrderDoesNotMatter() {
        XCTAssertEqual(PairCandidate("a", "b"), PairCandidate("b", "a"))
        XCTAssertNotEqual(PairCandidate("a", "b", turns: 1), PairCandidate("b", "a", turns: 1))
    }

    func testShakeAndBlurRaiseSmear() {
        let sharp = Fixture.scene(seed: 3, shapes: 120)
        let base = BlurEstimator.measure(sharp)!
        XCTAssertLessThan(base.smear, 0.36)
        XCTAssertGreaterThan(BlurEstimator.measure(shaken(sharp, by: 16))!.smear, 0.5)
        XCTAssertGreaterThan(BlurEstimator.measure(Fixture.blurred(sharp, factor: 8))!.smear, 0.5)
    }

    let normal = ImageMetrics(meanLuma: 0.5, lumaStdDev: 0.2, p95Luma: 0.9, darkFraction: 0, brightFraction: 0, sharpness: 900,
                              globalSharpness: 500, edgeDensity: 0.1, pHash: 1, dHash: 1)
    func blur(_ smear: Float, texture: Float = 0.9) -> BlurMeasure { BlurMeasure(blur: smear * 0.6, smear: smear, streaks: 0.3, texture: texture) }

    func testShakyPhotoWithStrongEdgesIsBlurry() {
        // The edge-strength test alone calls this sharp.
        XCTAssertLessThan(JunkClassifier.scores(normal, aesthetics: -0.1).blurry, 0.1)
        XCTAssertGreaterThan(JunkClassifier.scores(normal, aesthetics: -0.1, blur: blur(0.6)).blurry, 0.9)
        XCTAssertEqual(JunkClassifier.scores(normal, aesthetics: -0.1, blur: blur(0.25)).blurry, 0)
    }

    func testWellRatedMotionShotIsNotBlurry() {
        XCTAssertEqual(JunkClassifier.scores(normal, aesthetics: 0.4, blur: blur(0.7)).blurry, 0)
    }

    func testSmearedShotWithNothingInItIsAccidental() {
        let s = JunkClassifier.scores(normal, aesthetics: -0.9, blur: blur(0.6), subject: 0)
        XCTAssertGreaterThan(s.accidental, 0.9)
        // Same picture with a person or pet in it: blurry, but you meant to take it.
        let withDog = JunkClassifier.scores(normal, aesthetics: -0.9, blur: blur(0.6), subject: 0.95)
        XCTAssertLessThan(withDog.accidental, 0.1)
        XCTAssertGreaterThan(withDog.blurry, 0.9)
    }

    func testPoorlyRatedButSharpPhotoIsNotAccidental() {
        XCTAssertEqual(JunkClassifier.scores(normal, aesthetics: -0.9, blur: blur(0.2), subject: 0).accidental, 0)
    }
}

final class SeriesRankerTests: XCTestCase {
    func shot(_ id: String, at seconds: Double = 0, rating: Float = 0.3, smear: Float = 0.2, detail: Float = 500, faces: [FaceInfo] = [],
              favorite: Bool = false, edited: Bool = false, look: Float = 0, copy: Int? = nil) -> SeriesShot {
        SeriesShot(id: id, created: Date(timeIntervalSince1970: seconds), isFavorite: favorite, isEdited: edited, aesthetics: rating,
                   blur: BlurMeasure(blur: smear, smear: smear, streaks: 0, texture: 1), quality: ShotQuality(faces: faces, sharpness: detail),
                   featurePrint: [look, 0], copyGroup: copy)
    }
    func face(_ quality: Float = 0.6, eyes: Float? = 0.3) -> FaceInfo { FaceInfo(area: 0.1, quality: quality, eyeOpenness: eyes, sharpness: 300) }

    func testSharpestWins() {
        let p = SeriesRanker.picks([shot("a", smear: 0.6, detail: 100), shot("b"), shot("c", smear: 0.4, detail: 300)])
        XCTAssertEqual(p, [SeriesPick(id: "b", reason: "it's the sharpest")])
    }

    func testBlinkLoses() {
        let p = SeriesRanker.picks([shot("a", rating: 0.35, faces: [face(), face(0.6, eyes: 0.08)]), shot("b", faces: [face(), face()])])
        XCTAssertEqual(p, [SeriesPick(id: "b", reason: "everyone's eyes are open")])
    }

    func testFavoriteAlwaysStaysAndLeads() {
        let p = SeriesRanker.picks([shot("a", rating: -0.5, smear: 0.7, favorite: true), shot("b", rating: 0.8)])
        XCTAssertEqual(p.map(\.id), ["a"])
        let two = SeriesRanker.picks([shot("a", favorite: true), shot("b", favorite: true, look: 0.1), shot("c", rating: 0.9)])
        XCTAssertEqual(Set(two.map(\.id)), ["a", "b"])
    }

    func testShortSeriesKeepsOne() {
        XCTAssertEqual(SeriesRanker.picks([shot("a"), shot("b", at: 20, look: 1), shot("c", at: 40, look: 2)]).count, 1)
    }

    func testLongSeriesKeepsSeveralDifferentMoments() {
        let shots = (0..<9).map { shot("s\($0)", at: Double($0 * 5), look: Float($0 / 3)) }   // three poses, three frames each
        let p = SeriesRanker.picks(shots)
        XCTAssertEqual(p.count, 3)
        XCTAssertEqual(Set(p.map { $0.id.dropFirst().first!.wholeNumberValue! / 3 }), [0, 1, 2])
        XCTAssertEqual(SeriesRanker.picks(shots, several: false).count, 1)
    }

    func testFurtherPicksMustBeGood() {
        var shots = (0..<8).map { shot("s\($0)", at: Double($0 * 5), smear: 0.6, look: Float($0)) }
        shots[4] = shot("best", at: 20, look: 4)
        XCTAssertEqual(SeriesRanker.picks(shots).map(\.id), ["best"])
    }

    func testNeverKeepsTwoCopiesOfOneShot() {
        var shots: [SeriesShot] = []
        for i in 0..<8 { shots.append(shot("s\(i)", at: Double(i), rating: i < 2 ? 0.4 : 0.3, look: Float(i), copy: i < 2 ? 7 : nil)) }
        let p = Set(SeriesRanker.picks(shots).map(\.id))
        XCTAssertFalse(p.isSuperset(of: ["s0", "s1"]))
    }

    func testOrderDoesNotChangeThePick() {
        var shots: [SeriesShot] = []
        for i in 0..<12 {
            let rating = Float(i * 7 % 5) / 10, detail = Float(200 + i * 31 % 300)
            shots.append(shot("s\(i)", at: Double(i * 4), rating: rating, detail: detail, look: Float(i % 4)))
        }
        let expected = SeriesRanker.picks(shots)
        for _ in 0..<20 { XCTAssertEqual(SeriesRanker.picks(shots.shuffled()).map(\.id), expected.map(\.id)) }
    }

    func testEmptyAndMissingData() {
        XCTAssertTrue(SeriesRanker.picks([]).isEmpty)
        XCTAssertEqual(SeriesRanker.picks([SeriesShot(id: "x"), SeriesShot(id: "y")]).count, 1)
    }

    /// Every reason Sift can give has a short tag, so Quick Sift never shows a pick without saying why.
    func testEveryReasonHasATag() {
        for rule in KeepRule.allCases {
            for test in KeeperRanker.tests(for: rule) { XCTAssertEqual(KeeperRanker.tag(for: test.reason), test.tag) }
        }
        func parts(_ p: SeriesRanker.Part) -> [[SeriesRanker.Part: Float]] { [[p: 1], [p: 0]] }
        let shots = [SeriesShot(id: "a"), SeriesShot(id: "b")]
        for part in SeriesRanker.Part.allCases {
            XCTAssertNotNil(SeriesRanker.tag(for: SeriesRanker.reason(0, parts(part), shots)), "\(part)")
        }
        XCTAssertEqual(SeriesRanker.tag(for: SeriesRanker.reason(0, [[:], [:]], shots)), "Best overall")
        XCTAssertEqual(SeriesRanker.tag(for: SeriesRanker.picks([SeriesShot(id: "a", isFavorite: true), SeriesShot(id: "b")]).first!.reason), "Favorite")
    }
}
