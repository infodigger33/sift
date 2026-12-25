import XCTest
import CoreGraphics
@testable import SiftCore

/// Synthetic images: random shapes drawn with a seeded generator, optionally blurred, darkened or flattened.
enum Fixture {
    struct RNG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state }
    }

    static func scene(seed: UInt64, width: Int = 640, height: Int = 480, brightness: CGFloat = 1, shapes: Int = 60) -> CGImage {
        var rng = RNG(state: seed)
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.5 * brightness, green: 0.6 * brightness, blue: 0.7 * brightness, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for _ in 0..<shapes {
            let r = CGFloat.random(in: 0...1, using: &rng) * brightness
            let g = CGFloat.random(in: 0...1, using: &rng) * brightness
            let b = CGFloat.random(in: 0...1, using: &rng) * brightness
            ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
            let rect = CGRect(x: .random(in: 0...CGFloat(width), using: &rng), y: .random(in: 0...CGFloat(height), using: &rng),
                              width: .random(in: 10...CGFloat(width) / 3, using: &rng), height: .random(in: 10...CGFloat(height) / 3, using: &rng))
            if Bool.random(using: &rng) { ctx.fillEllipse(in: rect) } else { ctx.fill(rect) }
        }
        return ctx.makeImage()!
    }

    static func flat(gray: CGFloat, width: Int = 640, height: Int = 480) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    /// Box blur by repeated down- and up-scaling.
    static func blurred(_ image: CGImage, factor: Int) -> CGImage {
        resized(resized(image, width: image.width / factor, height: image.height / factor), width: image.width, height: image.height)
    }

    static func shifted(_ image: CGImage, dx: CGFloat, dy: CGFloat) -> CGImage {
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -dx, y: -dy, width: CGFloat(image.width) + 2 * dx, height: CGFloat(image.height) + 2 * dy))
        return ctx.makeImage()!
    }

    static func resized(_ image: CGImage, width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    static func item(_ id: String, _ image: CGImage, created: Date? = nil, screenshot: Bool = false, vision: Bool = true) -> GroupingItem {
        let a = ImageAnalyzer.analyze(image, useVision: vision)!
        return GroupingItem(id: id, created: created, width: image.width, height: image.height,
                            pHash: a.metrics.pHash, dHash: a.metrics.dHash, featurePrint: a.featurePrint, thumbnail: a.thumbnail,
                            meanLuma: a.metrics.meanLuma, sharpness: a.metrics.sharpness, isScreenshot: screenshot)
    }
}

final class JunkTests: XCTestCase {
    func scores(_ image: CGImage) -> JunkScores {
        JunkClassifier.scores(ImageAnalyzer.metrics(for: image)!, aesthetics: nil)
    }
    func classify(_ image: CGImage) -> JunkKind? {
        JunkClassifier.classify(scores(image)) { _ in 0.4 }
    }

    func testSharpSceneIsNotJunk() {
        XCTAssertNil(classify(Fixture.scene(seed: 1)))
    }

    func testBlackFrameIsDark() {
        XCTAssertEqual(classify(Fixture.flat(gray: 0.02)), .dark)
        XCTAssertEqual(classify(Fixture.scene(seed: 2, brightness: 0.08)), .dark)
    }

    func testDimButVisibleSceneIsNotDark() {
        XCTAssertLessThan(scores(Fixture.scene(seed: 3, brightness: 0.45)).dark, 0.5)
    }

    func testFlatWallIsBlank() {
        XCTAssertEqual(classify(Fixture.flat(gray: 0.7)), .blank)
    }

    func testWhiteFrameIsBlank() {
        XCTAssertEqual(classify(Fixture.flat(gray: 0.98)), .blank)
    }

    func testHeavyBlurIsBlurry() {
        XCTAssertEqual(classify(Fixture.blurred(Fixture.scene(seed: 4), factor: 24)), .blurry)
    }

    func testBlurScoreGrowsWithBlur() {
        let base = Fixture.scene(seed: 5)
        let s0 = scores(base).blurry, s1 = scores(Fixture.blurred(base, factor: 4)).blurry, s2 = scores(Fixture.blurred(base, factor: 20)).blurry
        XCTAssertLessThanOrEqual(s0, s1)
        XCTAssertLessThan(s1, s2)
    }

    func testSensitivityCutoffs() {
        XCTAssertEqual(JunkClassifier.cutoff(sensitivity: 0), 1)
        XCTAssertGreaterThan(JunkClassifier.cutoff(sensitivity: 0.3), JunkClassifier.cutoff(sensitivity: 0.7))
    }
}

final class GroupingTests: XCTestCase {
    func testResizedCopyIsDuplicate() {
        let a = Fixture.scene(seed: 10, width: 1200, height: 900)
        let b = Fixture.resized(a, width: 600, height: 450)
        let (dups, _) = Grouper.cluster([Fixture.item("a", a), Fixture.item("b", b), Fixture.item("c", Fixture.scene(seed: 11))])
        XCTAssertEqual(dups.count, 1)
        XCTAssertEqual(Set(dups[0].memberIDs), ["a", "b"])
    }

    func testDifferentPhotosAreNotDuplicates() {
        let items = (20..<30).map { Fixture.item("p\($0)", Fixture.scene(seed: UInt64($0))) }
        XCTAssertTrue(Grouper.cluster(items).duplicates.isEmpty)
    }

    func testBlurredCopyIsNotADuplicate() {
        let a = Fixture.scene(seed: 12)
        let (dups, _) = Grouper.cluster([Fixture.item("a", a), Fixture.item("blur", Fixture.blurred(a, factor: 16))])
        XCTAssertTrue(dups.isEmpty)
    }

    func testDarkenedCopyIsNotADuplicate() {
        let (dups, _) = Grouper.cluster([Fixture.item("a", Fixture.scene(seed: 13)), Fixture.item("dark", Fixture.scene(seed: 13, brightness: 0.6))])
        XCTAssertTrue(dups.isEmpty)
    }

    func testWorksWithoutFeaturePrints() {
        let a = Fixture.scene(seed: 14, width: 1000, height: 750)
        let (dups, _) = Grouper.cluster([Fixture.item("a", a, vision: false),
                                          Fixture.item("b", Fixture.resized(a, width: 500, height: 375), vision: false)])
        XCTAssertEqual(dups.count, 1)
    }

    func testSimilarShotsNeedToBeCloseInTime() {
        // Same scene with a few extra shapes: alike, but not the same picture.
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        let base = Fixture.scene(seed: 15, shapes: 60)
        let variant = Fixture.scene(seed: 15, shapes: 64)
        let near = Grouper.cluster([Fixture.item("a", base, created: t), Fixture.item("b", variant, created: t.addingTimeInterval(5))])
        let far = Grouper.cluster([Fixture.item("a", base, created: t), Fixture.item("b", variant, created: t.addingTimeInterval(3600))])
        XCTAssertTrue(near.duplicates.isEmpty && far.duplicates.isEmpty, "edits are not duplicates")
        XCTAssertEqual(near.similar.count, 1)
        XCTAssertTrue(far.similar.isEmpty)
    }

    func testTimeZoneShiftedCopyMatchesWithLooserCheck() {
        // A heavily shrunk copy whose clock is 5 hours off but keeps minutes and seconds.
        let t = Date(timeIntervalSince1970: 1_700_000_123)
        let a = Fixture.scene(seed: 16, width: 1600, height: 1200)
        let b = Fixture.resized(a, width: 400, height: 300)
        let (dups, _) = Grouper.cluster([Fixture.item("a", a, created: t), Fixture.item("b", b, created: t.addingTimeInterval(5 * 3600))])
        XCTAssertEqual(dups.count, 1)
    }

    func testDarkArtisticPhotoIsNotJunkWhenAppleRatesItWell() {
        let m = ImageAnalyzer.metrics(for: Fixture.scene(seed: 17, brightness: 0.08))!
        XCTAssertGreaterThan(JunkClassifier.scores(m, aesthetics: -0.95).dark, 0.6)
        XCTAssertLessThan(JunkClassifier.scores(m, aesthetics: 0.3).dark, 0.05)
    }

    func testBurstFramesTakenTheSameSecondAreNotDuplicates() {
        let t = Date(timeIntervalSince1970: 1_700_000_500)
        // Next frame: the camera moved a little (2% of the frame).
        let a = Fixture.scene(seed: 18), b = Fixture.shifted(a, dx: 13, dy: 7)
        XCTAssertTrue(Grouper.cluster([Fixture.item("a", a, created: t), Fixture.item("b", b, created: t)]).duplicates.isEmpty)
    }

    func testExactCopyTakenTheSameSecondIsADuplicate() {
        let t = Date(timeIntervalSince1970: 1_700_000_500)
        let a = Fixture.scene(seed: 19)
        XCTAssertEqual(Grouper.cluster([Fixture.item("a", a, created: t), Fixture.item("b", a, created: t)]).duplicates.count, 1)
    }

    func testClusterIDIsOrderIndependent() {
        XCTAssertEqual(PhotoCluster(memberIDs: ["b", "a"], kind: .duplicate, spread: 0).id,
                       PhotoCluster(memberIDs: ["a", "b"], kind: .duplicate, spread: 0).id)
    }

    func testHashTreeFindsAllWithinRadius() {
        var tree = HashTree()
        var rng = Fixture.RNG(state: 99)
        let hashes = (0..<500).map { _ in UInt64.random(in: .min ... .max, using: &rng) }
        for (i, h) in hashes.enumerated() { tree.insert(h, item: i) }
        let query = hashes[7] ^ 0b1011
        let expected = Set(hashes.indices.filter { Hash64.distance(hashes[$0], query) <= 6 })
        XCTAssertEqual(Set(tree.query(query, radius: 6)), expected)
        XCTAssertTrue(expected.contains(7))
    }

    func testHashIndexMatchesBruteForce() {
        var rng = Fixture.RNG(state: 7)
        // Clustered hashes: random bases with a few bits flipped, like real near-duplicates.
        var hashes: [UInt64] = []
        for _ in 0..<300 {
            let base = UInt64.random(in: .min ... .max, using: &rng)
            hashes.append(base)
            for _ in 0..<3 {
                var h = base
                for _ in 0..<Int.random(in: 0...12, using: &rng) { h ^= 1 << UInt64.random(in: 0..<64, using: &rng) }
                hashes.append(h)
            }
        }
        for radius in [6, 10, 14] {
            let index = HashIndex(hashes, radius: radius)
            for i in stride(from: 0, to: hashes.count, by: 37) {
                let expected = Set(hashes.indices.filter { Hash64.distance(hashes[$0], hashes[i]) <= radius })
                XCTAssertEqual(Set(index.neighbors(of: i)), expected, "radius \(radius) item \(i)")
            }
        }
    }
}

final class KeeperTests: XCTestCase {
    let day: TimeInterval = 86_400
    lazy var t0 = Date(timeIntervalSince1970: 1_700_000_000)

    /// iPhone original vs a full-size Google Photos re-save: the JPEG is bigger, but the original must win.
    func testOriginalBeatsBiggerFullSizeJPEG() {
        let original = CopyInfo(id: "orig", isLivePhoto: true, format: "HEIC", pixelCount: 4032 * 3024, fileSize: 2_100_000,
                                hasLocation: true, created: t0, filename: "IMG_1234.HEIC")
        let google = CopyInfo(id: "google", format: "JPEG", pixelCount: 4032 * 3024, fileSize: 3_800_000,
                              hasLocation: false, created: t0.addingTimeInterval(5 * 3600), filename: "IMG_1234.JPG")
        let best = KeeperRanker.best([google, original], rule: .original)
        XCTAssertEqual(best?.id, "orig")
        XCTAssertEqual(best?.reason, "it's a Live Photo")
        XCTAssertEqual(KeeperRanker.best([original, google], rule: .original)?.id, "orig")
        XCTAssertEqual(KeeperRanker.best([original, google], rule: .largest)?.id, "google")
    }

    func testNotLiveStillPrefersHEIC() {
        let original = CopyInfo(id: "orig", format: "HEIC", pixelCount: 100, fileSize: 1, created: t0)
        let google = CopyInfo(id: "google", format: "JPEG", pixelCount: 100, fileSize: 9, created: t0)
        XCTAssertEqual(KeeperRanker.best([google, original], rule: .original)?.reason, "it's in the iPhone camera's original format")
        XCTAssertEqual(KeeperRanker.best([google, original], rule: .original)?.id, "orig")
    }

    func testShrunkCopyLosesOnResolution() {
        let original = CopyInfo(id: "orig", format: "JPEG", pixelCount: 8064 * 6048, fileSize: 6_000_000, created: t0)
        let saver = CopyInfo(id: "saver", isLivePhoto: true, format: "HEIC", pixelCount: 4608 * 3456, fileSize: 9_000_000, created: t0)
        XCTAssertEqual(KeeperRanker.best([saver, original], rule: .original)?.id, "orig")
    }

    func testImportDatedCopyLoses() {
        let original = CopyInfo(id: "orig", format: "JPEG", pixelCount: 100, fileSize: 1, created: t0)
        let imported = CopyInfo(id: "imp", format: "JPEG", pixelCount: 100, fileSize: 5, created: t0.addingTimeInterval(700 * day))
        XCTAssertEqual(KeeperRanker.best([imported, original], rule: .original)?.id, "orig")
        XCTAssertEqual(KeeperRanker.best([imported, original], rule: .oldest)?.id, "orig")
        // A few hours apart (time zone) is not evidence of an import: a clearly bigger file wins.
        let shifted = CopyInfo(id: "tz", format: "JPEG", pixelCount: 100, fileSize: 5, created: t0.addingTimeInterval(5 * 3600))
        XCTAssertEqual(KeeperRanker.best([shifted, original], rule: .original)?.id, "tz")
    }

    /// The same screenshot saved twice minutes apart: sizes differ by 1%, so keep the first one.
    func testNearSameSizeKeepsFirstSaved() {
        let first = CopyInfo(id: "first", format: "PNG", pixelCount: 100, fileSize: 1_000_000, created: t0)
        let second = CopyInfo(id: "second", format: "PNG", pixelCount: 100, fileSize: 1_010_000, created: t0.addingTimeInterval(120))
        let best = KeeperRanker.best([second, first], rule: .original)
        XCTAssertEqual(best?.id, "first")
        XCTAssertEqual(best?.reason, "it was saved first")
    }

    func testIdenticalTwinsHaveNoReason() {
        let a = CopyInfo(id: "a", format: "JPEG", pixelCount: 100, fileSize: 5, created: t0)
        let b = CopyInfo(id: "b", format: "JPEG", pixelCount: 100, fileSize: 5, created: t0)
        XCTAssertNil(KeeperRanker.best([b, a], rule: .original)?.reason)
    }

    func testFavoriteAndEditsWin() {
        let a = CopyInfo(id: "a", isLivePhoto: true, format: "HEIC", pixelCount: 200)
        let fav = CopyInfo(id: "fav", isFavorite: true, format: "JPEG", pixelCount: 100)
        let edited = CopyInfo(id: "ed", hasAdjustments: true, format: "JPEG", pixelCount: 100)
        XCTAssertEqual(KeeperRanker.best([a, fav, edited], rule: .original)?.id, "fav")
        XCTAssertEqual(KeeperRanker.best([a, edited], rule: .original)?.id, "ed")
    }

    func testCopyNames() {
        XCTAssertTrue(CopyInfo(id: "", filename: "IMG_1234(1).jpg").looksLikeCopyName)
        XCTAssertTrue(CopyInfo(id: "", filename: "IMG_1234-edited.jpg").looksLikeCopyName)
        XCTAssertFalse(CopyInfo(id: "", filename: "IMG_1234.HEIC").looksLikeCopyName)
        XCTAssertFalse(CopyInfo(id: "", filename: "Screenshot 2023-05-01.png").looksLikeCopyName)
    }

    func testOrderIndependent() {
        let copies = (0..<5).map { CopyInfo(id: "\($0)", format: $0 % 2 == 0 ? "JPEG" : "HEIC", pixelCount: 100 + $0 % 3, fileSize: Int64($0)) }
        let first = KeeperRanker.best(copies, rule: .original)?.id
        XCTAssertEqual(KeeperRanker.best(copies.reversed(), rule: .original)?.id, first)
        XCTAssertEqual(KeeperRanker.best(copies.shuffled(), rule: .original)?.id, first)
    }

    func testOriginalMOVBeatsMP4() {
        let mov = CopyInfo(id: "mov", format: "MOV", pixelCount: 100, fileSize: 1, created: t0)
        let mp4 = CopyInfo(id: "mp4", format: "MP4", pixelCount: 100, fileSize: 2, created: t0)
        XCTAssertEqual(KeeperRanker.best([mp4, mov], rule: .original)?.id, "mov")
    }
}

final class VideoGroupingTests: XCTestCase {
    func video(_ id: String, _ duration: Double, hash: UInt64 = 0xF0F0_1234_ABCD_5555, contrast: Float = 0.3) -> GroupingItem {
        let thumb = [UInt8](repeating: 120, count: 1024)
        return GroupingItem(id: id, created: Date(timeIntervalSince1970: 1_700_000_000), width: 1920, height: 1080,
                            pHash: hash, dHash: hash, featurePrint: nil, thumbnail: thumb, meanLuma: 0.4, sharpness: 50,
                            isScreenshot: false, format: "com.apple.quicktime-movie", duration: duration, contrast: contrast)
    }

    func testSameLengthVideosMatch() {
        let r = Grouper.cluster([video("a", 32.4), video("b", 32.5)], options: .normal)
        XCTAssertEqual(r.duplicates.count, 1)
    }

    func testDifferentLengthVideosDoNotMatch() {
        XCTAssertEqual(Grouper.cluster([video("a", 32.4), video("b", 41.0)], options: .normal).duplicates.count, 0)
    }

    func testBlackOpeningFrameNeedsExactLength() {
        XCTAssertEqual(Grouper.cluster([video("a", 32.4, contrast: 0.01), video("b", 32.8, contrast: 0.01)], options: .normal).duplicates.count, 0)
        XCTAssertEqual(Grouper.cluster([video("a", 32.40, contrast: 0.01), video("b", 32.45, contrast: 0.01)], options: .normal).duplicates.count, 1)
    }

    func testVideoNeverMatchesPhoto() {
        var photo = video("p", 0)
        photo.duration = 0
        XCTAssertEqual(Grouper.cluster([video("a", 10), photo], options: .normal).duplicates.count, 0)
    }

    /// Two copies of one video whose preview frames came out completely different.
    func copy(_ id: String, name: String, duration: Double, at seconds: Double, hash: UInt64,
              width: Int = 1080, height: Int = 1920) -> GroupingItem {
        var v = video(id, duration, hash: hash)
        v.name = name; v.width = width; v.height = height
        v.created = Date(timeIntervalSince1970: seconds)
        return v
    }
    let frameA: UInt64 = 0xF0F0_1234_ABCD_5555, frameB: UInt64 = 0x0F0F_EDCB_5432_AAAA

    func testSameNameTimeAndLengthMatchDespiteDifferentFrames() {
        let r = Grouper.cluster([copy("a", name: "IMG_3371.MOV", duration: 25.2, at: 1000, hash: frameA, width: 2160, height: 3840),
                                 copy("b", name: "IMG_3371.MP4", duration: 25.25, at: 1000, hash: frameB, width: 720, height: 1280)])
        XCTAssertEqual(r.duplicates.count, 1)
    }

    func testRotatedCopyMatches() {
        let r = Grouper.cluster([copy("a", name: "IMG_1583.MOV", duration: 0.8, at: 1000, hash: frameA, width: 1080, height: 1920),
                                 copy("b", name: "IMG_1583.MOV", duration: 0.8, at: 1000, hash: frameB, width: 1920, height: 1080)])
        XCTAssertEqual(r.duplicates.count, 1)
    }

    func testWrongTimeZoneCopyMatches() {
        let r = Grouper.cluster([copy("a", name: "IMG_3400.MOV", duration: 11.9, at: 1000, hash: frameA),
                                 copy("b", name: "IMG_3400.MP4", duration: 12.0, at: 1000 + 5 * 3600, hash: frameB)])
        XCTAssertEqual(r.duplicates.count, 1)
    }

    func testSameTimeAndLengthButDifferentNamesDoNotMatch() {
        // Apps save series of equal-length clips a second apart.
        let r = Grouper.cluster([copy("a", name: "filtered-E73EF094.mov", duration: 9.9, at: 1000, hash: frameA),
                                 copy("b", name: "filtered-CCB31E6E.mov", duration: 9.9, at: 1001, hash: frameB)])
        XCTAssertEqual(r.duplicates.count, 0)
    }

    func testSameNameDifferentLengthDoesNotMatch() {
        let r = Grouper.cluster([copy("a", name: "IMG_0001.MOV", duration: 9.9, at: 1000, hash: frameA),
                                 copy("b", name: "IMG_0001.MOV", duration: 14.2, at: 1000, hash: frameB)])
        XCTAssertEqual(r.duplicates.count, 0)
    }

    func testSameNameOnAnotherDayNeedsSimilarFrame() {
        // iPhone file numbers repeat every 10,000 shots, so a name match on another day is weak evidence alone.
        let r = Grouper.cluster([copy("a", name: "IMG_0001.MOV", duration: 9.9, at: 1000, hash: frameA),
                                 copy("b", name: "IMG_0001.MOV", duration: 9.9, at: 1000 + 400 * 86_400, hash: frameB)])
        XCTAssertEqual(r.duplicates.count, 0)
    }

    func testNameStem() {
        XCTAssertEqual(copy("a", name: "IMG_3371 (1).mp4", duration: 1, at: 0, hash: 0).nameStem, "img_3371")
        XCTAssertEqual(copy("a", name: "IMG_3371-edited.MOV", duration: 1, at: 0, hash: 0).nameStem, "img_3371")
        XCTAssertEqual(copy("a", name: "recorded-1194254855717.mp4", duration: 1, at: 0, hash: 0).nameStem, "recorded-1194254855717")
    }
}
