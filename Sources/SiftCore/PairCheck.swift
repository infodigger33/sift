import Foundation
import CoreGraphics

/// How two pictures differ when compared up close, block by block.
///
/// The 32 x 32 thumbnails used to find candidates can't tell two chat screenshots or two burst frames apart.
/// At this size a re-saved copy differs a little everywhere, while a different picture differs a lot somewhere.
public struct PairDifference: Sendable, Equatable, Codable {
    /// Average difference over the picture, 0 ... 255.
    public var mean: Float
    /// Difference of the worst 1% of blocks. This is what separates copies from look-alikes.
    public var worst: Float
    /// Share of blocks that clearly differ, 0 ... 1.
    public var changed: Float
    public init(mean: Float, worst: Float, changed: Float) { self.mean = mean; self.worst = worst; self.changed = changed }

    /// Whether these are copies of one picture. Screens are compared more strictly, because two moments of the same app
    /// differ only in small text. Nearly black or blank pictures hardly differ at all, so they have to match closely.
    public func isCopy(screenshot: Bool, contrast: Float, strictness: Float) -> Bool {
        var limit = screenshot ? strictness * 0.6 : strictness
        if contrast < 0.06 { limit = min(limit, max(1.5, contrast * 50)) }
        // A new time in the status bar covers too few blocks to count as the worst 1%, but it does change some.
        // On the real library, copies change none, while screens taken a second apart always change a few.
        let changeLimit: Float = screenshot ? 0 : strictness / 4500
        return worst <= limit && changed <= changeLimit
    }
}

public enum PairCheck {
    /// Longest side the pictures are compared at. Text in a phone screenshot is still distinguishable.
    public static let side = 1024
    static let block = 16

    /// A picture prepared for comparison: grayscale, at most `side` pixels long.
    public struct Plate: Sendable {
        public let pixels: [UInt8]
        public let width: Int
        public let height: Int
    }

    /// Renders `image` at an exact size, optionally turned by quarter turns counter-clockwise, so both pictures line up.
    public static func plate(_ image: CGImage, width: Int, height: Int, quarterTurns: Int = 0) -> Plate? {
        let turns = ((quarterTurns % 4) + 4) % 4
        let w = turns % 2 == 0 ? width : height, h = turns % 2 == 0 ? height : width
        guard let gray = ImageAnalyzer.grayscale(image, width: w, height: h, quality: .high) else { return nil }
        guard turns != 0 else { return Plate(pixels: gray, width: width, height: height) }
        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let (sx, sy): (Int, Int)
                switch turns {
                case 1: (sx, sy) = (w - 1 - y, x)
                case 2: (sx, sy) = (w - 1 - x, h - 1 - y)
                default: (sx, sy) = (y, h - 1 - x)
                }
                out[y * width + x] = gray[sy * w + sx]
            }
        }
        return Plate(pixels: out, width: width, height: height)
    }

    /// Compares two pictures. `quarterTurns` turns `b` first.
    public static func compare(_ a: CGImage, _ b: CGImage, quarterTurns: Int = 0) -> PairDifference? {
        guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return nil }
        // Compare at the smaller picture's size, so a shrunken copy isn't penalised for its missing detail.
        let long = min(side, max(a.width, a.height), max(b.width, b.height))
        let scale = Double(long) / Double(max(a.width, a.height))
        let w = max(block, Int((Double(a.width) * scale).rounded())), h = max(block, Int((Double(a.height) * scale).rounded()))
        guard let pa = plate(a, width: w, height: h), let pb = plate(b, width: w, height: h, quarterTurns: quarterTurns) else { return nil }
        return difference(pa, pb)
    }

    public static func difference(_ a: Plate, _ b: Plate) -> PairDifference? {
        guard a.width == b.width, a.height == b.height, a.width >= block, a.height >= block else { return nil }
        let w = a.width, h = a.height
        // Undo an overall brightness or contrast change (different encoders, colour profiles).
        var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0
        for i in 0..<a.pixels.count {
            let x = Double(a.pixels[i]), y = Double(b.pixels[i])
            sa += x; sb += y; saa += x * x; sbb += y * y
        }
        let n = Double(a.pixels.count)
        let ma = sa / n, mb = sb / n
        let da = max(0, saa / n - ma * ma).squareRoot(), db = max(0, sbb / n - mb * mb).squareRoot()
        let gain = db > 2 ? min(1.15, max(0.87, da / db)) : 1

        let bw = w / block, bh = h / block
        var blocks = [Float](repeating: 0, count: bw * bh)
        a.pixels.withUnsafeBufferPointer { pa in
            b.pixels.withUnsafeBufferPointer { pb in
                for by in 0..<bh {
                    for bx in 0..<bw {
                        // 2 x 2 averages damp compression noise and half-pixel resampling shifts.
                        var total = 0.0
                        var y = by * block
                        while y < (by + 1) * block {
                            var x = bx * block
                            while x < (bx + 1) * block {
                                let i = y * w + x
                                let va = Double(Int(pa[i]) + Int(pa[i + 1]) + Int(pa[i + w]) + Int(pa[i + w + 1])) / 4
                                let vb = Double(Int(pb[i]) + Int(pb[i + 1]) + Int(pb[i + w]) + Int(pb[i + w + 1])) / 4
                                total += abs((va - ma) - (vb - mb) * gain)
                                x += 2
                            }
                            y += 2
                        }
                        blocks[by * bw + bx] = Float(total / Double(block * block / 4))
                    }
                }
            }
        }
        let sorted = blocks.sorted()
        let mean = blocks.reduce(0, +) / Float(blocks.count)
        let worst = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))]
        return PairDifference(mean: mean, worst: worst, changed: Float(blocks.filter { $0 > 10 }.count) / Float(blocks.count))
    }
}
