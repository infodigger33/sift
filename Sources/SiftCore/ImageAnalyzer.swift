import Foundation
import CoreGraphics
import Vision
import Accelerate

public enum ImageAnalyzer {
    /// Longest side the pixel metrics are measured at. Photos supplies images near this size.
    public static let workingSize = 512

    /// Full analysis: pixel metrics plus Vision feature print and, with `rate`, the aesthetic score.
    /// Screenshots and videos skip the score: nothing uses it, and it is half the work.
    public static func analyze(_ image: CGImage, useVision: Bool = true, rate: Bool = true) -> ImageAnalysis? {
        guard let (metrics, thumbnail) = measure(image) else { return nil }
        guard useVision else { return ImageAnalysis(metrics: metrics, featurePrint: nil, aesthetics: nil, isUtility: nil, thumbnail: thumbnail, blur: BlurEstimator.measure(image)) }
        let v = vision(for: image, rate: rate)
        return ImageAnalysis(metrics: metrics, featurePrint: v.featurePrint, aesthetics: v.aesthetics, isUtility: v.isUtility,
                             thumbnail: thumbnail, blur: BlurEstimator.measure(image))
    }

    // MARK: - Vision

    public static func vision(for image: CGImage, rate: Bool = true) -> (featurePrint: [Float]?, aesthetics: Float?, isUtility: Bool?) {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let printRequest = VNGenerateImageFeaturePrintRequest()
        let aestheticsRequest = VNCalculateImageAestheticsScoresRequest()
        var print: [Float]?, score: Float?, utility: Bool?
        // Perform separately so one failing request does not discard the other.
        if (try? handler.perform([printRequest])) != nil, let obs = printRequest.results?.first {
            print = floats(from: obs)
        }
        if rate, (try? handler.perform([aestheticsRequest])) != nil, let obs = aestheticsRequest.results?.first {
            score = obs.overallScore
            utility = obs.isUtility
        }
        return (print, score, utility)
    }

    static func floats(from obs: VNFeaturePrintObservation) -> [Float]? {
        let count = obs.elementCount
        guard count > 0 else { return nil }
        switch obs.elementType {
        case .float:
            return obs.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(count)) }
        case .double:
            return obs.data.withUnsafeBytes { $0.bindMemory(to: Double.self).prefix(count).map { Float($0) } }
        default:
            return nil
        }
    }

    /// Euclidean distance between two feature prints (same scale Vision's `computeDistance` reports).
    public static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var result: Float = 0
        vDSP_distancesq(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result.squareRoot()
    }

    // MARK: - Pixel metrics

    public static func metrics(for image: CGImage) -> ImageMetrics? { measure(image)?.0 }

    /// Pixel metrics plus the 32 x 32 grayscale thumbnail they were partly computed from.
    public static func measure(_ image: CGImage) -> (ImageMetrics, [UInt8])? {
        let w0 = image.width, h0 = image.height
        guard w0 > 0, h0 > 0 else { return nil }
        let scale = min(1.0, Double(workingSize) / Double(max(w0, h0)))
        let w = max(16, Int((Double(w0) * scale).rounded())), h = max(16, Int((Double(h0) * scale).rounded()))
        guard let gray = grayscale(image, width: w, height: h, quality: .medium),
              let small = grayscale(image, width: 32, height: 32, quality: .high),
              let tiny = grayscale(image, width: 9, height: 8, quality: .high) else { return nil }

        // Brightness histogram.
        var histogram = [Int](repeating: 0, count: 256)
        for v in gray { histogram[Int(v)] += 1 }
        let n = Float(gray.count)
        var sum: Float = 0, sumSq: Float = 0
        for (value, count) in histogram.enumerated() where count > 0 {
            let x = Float(value) / 255, c = Float(count)
            sum += x * c; sumSq += x * x * c
        }
        let mean = sum / n
        let std = max(0, sumSq / n - mean * mean).squareRoot()
        var cumulative = 0, p95 = 255
        for (value, count) in histogram.enumerated() {
            cumulative += count
            if Float(cumulative) >= n * 0.95 { p95 = value; break }
        }
        let dark = Float(histogram[0..<26].reduce(0, +)) / n
        let bright = Float(histogram[243...].reduce(0, +)) / n

        // Laplacian variance, overall and in an 8 x 8 grid of tiles.
        let grid = 8
        var tileSum = [Double](repeating: 0, count: grid * grid)
        var tileSumSq = [Double](repeating: 0, count: grid * grid)
        var tileCount = [Int](repeating: 0, count: grid * grid)
        var allSum = 0.0, allSumSq = 0.0, edges = 0, total = 0
        gray.withUnsafeBufferPointer { p in
            for y in 1..<(h - 1) {
                let ty = min(grid - 1, y * grid / h)
                let row = y * w
                for x in 1..<(w - 1) {
                    let i = row + x
                    let lap = 4 * Int(p[i]) - Int(p[i - 1]) - Int(p[i + 1]) - Int(p[i - w]) - Int(p[i + w])
                    let d = Double(lap)
                    let t = ty * grid + min(grid - 1, x * grid / w)
                    tileSum[t] += d; tileSumSq[t] += d * d; tileCount[t] += 1
                    allSum += d; allSumSq += d * d
                    if abs(lap) > 24 { edges += 1 }
                    total += 1
                }
            }
        }
        func variance(_ s: Double, _ sq: Double, _ c: Int) -> Double { c > 1 ? max(0, sq / Double(c) - (s / Double(c)) * (s / Double(c))) : 0 }
        let tileVariances = (0..<(grid * grid)).map { variance(tileSum[$0], tileSumSq[$0], tileCount[$0]) }.sorted(by: >)
        // The 4th sharpest tile: a sharp subject on a blurred background still counts, a single noisy tile does not.
        let sharpness = tileVariances[min(3, tileVariances.count - 1)]
        let globalSharpness = variance(allSum, allSumSq, total)

        let metrics = ImageMetrics(meanLuma: mean, lumaStdDev: std, p95Luma: Float(p95) / 255,
                            darkFraction: dark, brightFraction: bright,
                            sharpness: Float(sharpness), globalSharpness: Float(globalSharpness),
                            edgeDensity: total > 0 ? Float(edges) / Float(total) : 0,
                            pHash: perceptualHash(small), dHash: differenceHash(tiny))
        return (metrics, small)
    }

    /// Renders the image as 8-bit grayscale, composited over white (for transparent PNGs).
    static func grayscale(_ image: CGImage, width: Int, height: Int, quality: CGInterpolationQuality) -> [UInt8]? {
        var buffer = [UInt8](repeating: 255, count: width * height)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = quality
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? buffer : nil
    }

    private static let cosines: [[Double]] = (0..<8).map { u in (0..<32).map { x in cos(Double((2 * x + 1) * u) * .pi / 64) } }

    /// Classic pHash: 8 x 8 low frequencies of a 32 x 32 DCT, thresholded at the median.
    static func perceptualHash(_ gray: [UInt8]) -> UInt64 {
        precondition(gray.count == 1024)
        var temp = [Double](repeating: 0, count: 256)
        for y in 0..<32 {
            for u in 0..<8 {
                var s = 0.0
                for x in 0..<32 { s += Double(gray[y * 32 + x]) * cosines[u][x] }
                temp[y * 8 + u] = s
            }
        }
        var dct = [Double](repeating: 0, count: 64)
        for v in 0..<8 {
            for u in 0..<8 {
                var s = 0.0
                for y in 0..<32 { s += temp[y * 8 + u] * cosines[v][y] }
                dct[v * 8 + u] = s
            }
        }
        let median = dct.dropFirst().sorted()[31]
        var hash: UInt64 = 0
        for i in 1..<64 where dct[i] > median { hash |= 1 << UInt64(i) }
        return hash
    }

    /// dHash: is each pixel brighter than its right neighbour, on a 9 x 8 thumbnail.
    static func differenceHash(_ gray: [UInt8]) -> UInt64 {
        precondition(gray.count == 72)
        var hash: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 where gray[y * 9 + x] > gray[y * 9 + x + 1] {
                hash |= 1 << UInt64(y * 8 + x)
            }
        }
        return hash
    }
}
