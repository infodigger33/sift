import Foundation

/// Pixel statistics measured from a downscaled copy of a photo. All luminance values are 0...1.
public struct ImageMetrics: Codable, Sendable, Equatable {
    /// Average brightness.
    public var meanLuma: Float
    /// Spread of brightness. Near zero means a flat, uniform image.
    public var lumaStdDev: Float
    /// 95th percentile brightness. A dark frame stays dark even in its brightest parts.
    public var p95Luma: Float
    /// Share of pixels that are nearly black.
    public var darkFraction: Float
    /// Share of pixels that are nearly white (blown out).
    public var brightFraction: Float
    /// Laplacian variance in the sharpest region of the image (robust to blurred backgrounds).
    public var sharpness: Float
    /// Laplacian variance over the whole image.
    public var globalSharpness: Float
    /// Share of pixels that sit on a strong edge.
    public var edgeDensity: Float
    /// 64-bit DCT perceptual hash.
    public var pHash: UInt64
    /// 64-bit gradient hash.
    public var dHash: UInt64

    public init(meanLuma: Float, lumaStdDev: Float, p95Luma: Float, darkFraction: Float, brightFraction: Float,
                sharpness: Float, globalSharpness: Float, edgeDensity: Float, pHash: UInt64, dHash: UInt64) {
        self.meanLuma = meanLuma; self.lumaStdDev = lumaStdDev; self.p95Luma = p95Luma
        self.darkFraction = darkFraction; self.brightFraction = brightFraction
        self.sharpness = sharpness; self.globalSharpness = globalSharpness; self.edgeDensity = edgeDensity
        self.pHash = pHash; self.dHash = dHash
    }
}

/// Everything learned about one image by `ImageAnalyzer`.
public struct ImageAnalysis: Sendable {
    public var metrics: ImageMetrics
    /// Vision feature print, used to compare images by content.
    public var featurePrint: [Float]?
    /// Apple's aesthetic score, -1 (least desirable) ... 1 (most desirable).
    public var aesthetics: Float?
    /// Apple flags receipts, documents, screenshots and similar "utility" images.
    public var isUtility: Bool?
    /// 32 x 32 grayscale thumbnail (1,024 bytes), for a pixel-level duplicate check.
    public var thumbnail: [UInt8]
    public var blur: BlurMeasure?

    public init(metrics: ImageMetrics, featurePrint: [Float]?, aesthetics: Float?, isUtility: Bool?, thumbnail: [UInt8],
                blur: BlurMeasure? = nil) {
        self.metrics = metrics; self.featurePrint = featurePrint; self.aesthetics = aesthetics; self.isUtility = isUtility
        self.thumbnail = thumbnail; self.blur = blur
    }
}

public enum Thumbnail {
    public static let side = 32
    /// The thumbnail turned counter-clockwise by quarter turns.
    static func turned(_ t: [UInt8], quarterTurns: Int) -> [UInt8] {
        let n = side - 1
        var out = t
        for y in 0...n {
            for x in 0...n {
                switch quarterTurns {
                case 1: out[y * side + x] = t[x * side + n - y]
                case 2: out[y * side + x] = t[(n - y) * side + n - x]
                case 3: out[y * side + x] = t[(n - x) * side + y]
                default: break
                }
            }
        }
        return out
    }
    /// Mean absolute difference of two 32 x 32 thumbnails, 0 ... 255, after matching their average brightness.
    public static func difference(_ a: [UInt8], _ b: [UInt8]) -> Float {
        guard a.count == side * side, b.count == a.count else { return .infinity }
        var sa = 0, sb = 0
        for i in 0..<a.count { sa += Int(a[i]); sb += Int(b[i]) }
        let offset = Float(sa - sb) / Float(a.count)
        var total: Float = 0
        for i in 0..<a.count { total += abs(Float(a[i]) - Float(b[i]) - offset) }
        return total / Float(a.count)
    }
}

public enum Hash64 {
    @inline(__always) public static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }
}
