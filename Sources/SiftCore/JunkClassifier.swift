import Foundation

/// Kinds of probably-accidental photos.
public enum JunkKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case accidental, blurry, dark, blank, lowQuality
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .accidental: return "Accidental Shots"
        case .dark: return "Dark & Black"
        case .blurry: return "Blurry"
        case .blank: return "Blank & Washed Out"
        case .lowQuality: return "Low Quality"
        }
    }

    public var symbol: String {
        switch self {
        case .accidental: return "hand.raised.slash.fill"
        case .dark: return "moon.fill"
        case .blurry: return "drop.halffull"
        case .blank: return "square.dashed"
        case .lowQuality: return "hand.thumbsdown"
        }
    }

    public var explanation: String {
        switch self {
        case .accidental: return "Photos you probably never meant to take: floors, pockets, fingers and smeared frames with nobody and nothing in particular in them."
        case .dark: return "Black or nearly black frames, usually taken by accident in a pocket or with a covered lens."
        case .blurry: return "Shaky or out-of-focus shots, including ones smeared by movement. Photos where any part of the frame is sharp, like a portrait with a blurred background, are not flagged."
        case .blank: return "Flat, featureless frames (a wall, a ceiling, a finger) and blown-out white shots."
        case .lowQuality: return "Photos Apple's on-device image model rates as poor: badly framed, badly exposed, or obviously unintended. Review these more carefully."
        }
    }

    /// Order in which a photo is assigned to a single category.
    public static let priority: [JunkKind] = [.dark, .blank, .accidental, .blurry, .lowQuality]
}

/// Badness scores, each 0 (fine) ... 1 (certainly this kind of bad photo).
public struct JunkScores: Sendable, Equatable {
    public var accidental: Float = 0
    public var dark: Float
    public var blurry: Float
    public var blank: Float
    public var lowQuality: Float

    public subscript(kind: JunkKind) -> Float {
        switch kind {
        case .accidental: return accidental
        case .dark: return dark
        case .blurry: return blurry
        case .blank: return blank
        case .lowQuality: return lowQuality
        }
    }
}

public enum JunkClassifier {
    @inline(__always) static func clamp01(_ x: Float) -> Float { min(1, max(0, x)) }

    /// Whether a photo is odd enough that looking for people, pets and other subjects in it is worthwhile.
    public static func needsSubjectCheck(_ m: ImageMetrics, aesthetics: Float?, blur: BlurMeasure?) -> Bool {
        accident(m, aesthetics: aesthetics, blur: blur, subject: 0) >= 0.3
    }

    /// Accidental: badly rated, and also smeared, dark or empty, with no clear subject.
    static func accident(_ m: ImageMetrics, aesthetics: Float?, blur: BlurMeasure?, subject: Float) -> Float {
        guard let aesthetics else { return 0 }
        let poor = clamp01((-0.35 - aesthetics) / 0.45)
        let smeared = blur.map { clamp01(($0.smear - 0.26) / 0.2) } ?? 0
        let dim = clamp01(1 - max(m.meanLuma / 0.3, m.p95Luma / 0.6))
        let empty = blur.map { clamp01((0.6 - $0.texture) / 0.4) } ?? 0
        return poor * max(smeared, dim, empty) * (1 - subject)
    }

    /// `subject` is how clearly the photo shows someone or something, 0 ... 1, or nil if nobody has looked yet.
    public static func scores(_ m: ImageMetrics, aesthetics: Float?, blur: BlurMeasure? = nil, subject: Float? = nil) -> JunkScores {
        // Dark: even the brightest parts of the frame are dim.
        let dark = clamp01(1 - max(m.meanLuma / 0.22, m.p95Luma / 0.45))

        // Blank: almost no variation and almost no edges, or mostly blown-out white.
        let flat = clamp01((0.16 - m.lumaStdDev) / 0.10) * clamp01(1 - m.edgeDensity / 0.02)
        let washed = clamp01((m.meanLuma - 0.80) / 0.15) * clamp01(1 - m.edgeDensity / 0.10)
        let blank = max(flat, washed)

        // Blurry: sharpest region has little fine detail. Log scale between "very blurry" and "acceptably sharp".
        let sharpLow: Float = 12, sharpHigh: Float = 260
        let s = log10(max(1, m.sharpness))
        let soft = clamp01((log10(sharpHigh) - s) / (log10(sharpHigh) - log10(sharpLow)))
        // Smear tells shaky photos apart from sharp ones far better than edge strength: on real photos with known blur
        // added, sharp ones measure 0.13 - 0.36 and shaken ones 0.4 - 0.8. A poor rating lowers the bar a little.
        let blurry: Float
        if let blur {
            let doubt = aesthetics.map { clamp01((0.05 - $0) / 0.75) } ?? 0
            blurry = clamp01((blur.smear + 0.12 * doubt - 0.36) / 0.18) * clamp01(blur.texture / 0.12)
        } else { blurry = soft }

        // Low quality: Apple's aesthetic score (-1 ... 1). Scores below about -0.15 start counting.
        let lowQuality: Float = aesthetics.map { clamp01((-0.15 - $0) / 0.55) } ?? 0

        // Intentional photos: low-key portraits, concerts, bokeh and snow scenes look "dark", "blurry" or "blank"
        // to pixel statistics, but Apple's model rates them normally. Accidental shots score about -0.8 to -1.
        // So a decent aesthetic score cancels the pixel-based verdicts.
        let intent: Float = aesthetics.map { clamp01(($0 + 0.6) / 0.6) } ?? 0
        let keep = 1 - intent

        // Only a good rating excuses blur: shaky photos often still get a middling one.
        let sharpKeep: Float = blur == nil ? keep : 1 - (aesthetics.map { clamp01(($0 + 0.1) / 0.35) } ?? 0)

        return JunkScores(accidental: accident(m, aesthetics: aesthetics, blur: blur, subject: subject ?? 0.4),
                          dark: dark * keep, blurry: blurry * sharpKeep, blank: blank * keep, lowQuality: lowQuality)
    }

    /// The minimum score needed at a given sensitivity (0 = only the most obvious, 1 = everything remotely suspect).
    public static func cutoff(sensitivity: Double) -> Float { Float(1 - min(1, max(0, sensitivity)) * 0.9) }

    /// The single category a photo falls into at the given sensitivities, if any.
    public static func classify(_ scores: JunkScores, sensitivity: (JunkKind) -> Double) -> JunkKind? {
        for kind in JunkKind.priority where scores[kind] >= cutoff(sensitivity: sensitivity(kind)) { return kind }
        return nil
    }
}
