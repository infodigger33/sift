import Foundation
import CoreGraphics

/// How blurred a picture is, judged by how much detail is left to lose.
///
/// Blurring a sharp picture again wipes out most of its fine edges; blurring an already blurred one changes little
/// (Crete et al., "The blur effect"). Unlike an edge-strength measure this isn't fooled by strong contrast,
/// so a shaky photo of bright lights counts as blurred.
public struct BlurMeasure: Sendable, Equatable, Codable {
    /// Blur of the sharpest parts of the picture, 0 (crisp) ... 1 (no fine detail anywhere).
    public var blur: Float
    /// The same, but in each part's most smeared direction. Much higher than `blur` in a shaky picture.
    public var smear: Float
    /// How strongly edges line up in one direction, 0 ... 1. Camera shake leaves streaks.
    public var streaks: Float
    /// Share of the picture with any texture to judge, 0 ... 1.
    public var texture: Float
    public init(blur: Float, smear: Float, streaks: Float, texture: Float) {
        self.blur = blur; self.smear = smear; self.streaks = streaks; self.texture = texture
    }
}

public enum BlurEstimator {
    static let grid = 8
    static let radius = 4

    public static func measure(_ image: CGImage) -> BlurMeasure? {
        let scale = min(1, Double(ImageAnalyzer.workingSize) / Double(max(image.width, image.height, 1)))
        let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
        guard w >= 64, h >= 64, let gray = ImageAnalyzer.grayscale(image, width: w, height: h, quality: .medium) else { return nil }
        return measure(gray, width: w, height: h)
    }

    /// Steps along the four directions edges are checked in: across, down and both diagonals.
    private static let directions = [(1, 0), (0, 1), (1, 1), (1, -1)]

    static func measure(_ gray: [UInt8], width w: Int, height h: Int) -> BlurMeasure {
        let tiles = grid * grid, margin = radius + 1
        var before = [[Float]](repeating: [Float](repeating: 0, count: tiles), count: 4)
        var lost = before
        var counts = [Float](repeating: 0, count: tiles)
        var xx = 0.0, yy = 0.0, xy = 0.0
        gray.withUnsafeBufferPointer { p in
            var y = margin
            while y < h - margin {
                let ty = y * grid / h
                var x = margin
                while x < w - margin {
                    let i = y * w + x, t = ty * grid + x * grid / w
                    counts[t] += 1
                    for (d, step) in directions.enumerated() {
                        let s = step.1 * w + step.0
                        let edge = abs(Int(p[i]) - Int(p[i - s]))
                        // The same edge after a 9-pixel box blur along this direction.
                        let soft = Float(abs(Int(p[i + radius * s]) - Int(p[i - (radius + 1) * s]))) / Float(2 * radius + 1)
                        before[d][t] += Float(edge)
                        lost[d][t] += max(0, Float(edge) - soft)
                    }
                    let gx = Double(Int(p[i + 1]) - Int(p[i - 1])), gy = Double(Int(p[i + w]) - Int(p[i - w]))
                    xx += gx * gx; yy += gy * gy; xy += gx * gy
                    x += 2
                }
                y += 2
            }
        }
        var least: [Float] = [], most: [Float] = []
        for t in 0..<tiles where counts[t] > 0 {
            let strongest = (0..<4).map { before[$0][t] / counts[t] }.max()!
            guard strongest > 1.5 else { continue }    // Flat wall or sky: nothing to judge.
            let values = (0..<4).map { before[$0][t] > 0 ? 1 - lost[$0][t] / before[$0][t] : 1 }
            least.append(values.min()!); most.append(values.max()!)
        }
        func lowest(_ v: [Float]) -> Float { v.isEmpty ? 1 : v.sorted()[min(v.count - 1, v.count / 6)] }
        let spread = ((xx - yy) * (xx - yy) + 4 * xy * xy).squareRoot()
        return BlurMeasure(blur: lowest(least), smear: lowest(most), streaks: Float(xx + yy > 0 ? spread / (xx + yy) : 0),
                           texture: Float(least.count) / Float(tiles))
    }
}
