import SwiftUI
import SiftCore

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

extension SkyPhase {
    /// The part of the day to show. SIFT_SKY="night" fixes it, for checking the layout.
    static func shown(at date: Date) -> SkyPhase { fixed ?? at(date) }
    private static let fixed = ProcessInfo.processInfo.environment["SIFT_SKY"].flatMap(SkyPhase.init)
}

/// Flat, printed-poster colors for one part of the day.
struct SkyPalette {
    let sky, horizon, sun, hill, ground, title: Color
    /// Where the sun or moon sits, as a share of the scene's size.
    let sunAt: UnitPoint

    /// `dark`: deeper colors for Dark Mode, with a sky white text shows up on.
    init(_ phase: SkyPhase, dark: Bool) {
        switch phase {
        case .sunrise where dark:
            self.init(0x7A4A5A, 0xAD6A66, 0xFFE3B8, 0x8A4350, 0x173F47, 0xFFFFFF, UnitPoint(x: 0.17, y: 0.56))
        case .day where dark:
            self.init(0x1F5F8C, 0x357FAA, 0xFFE08A, 0x2F6E45, 0x103D31, 0xFFFFFF, UnitPoint(x: 0.85, y: 0.50))
        case .sunset where dark:
            self.init(0x8A3F2E, 0xBF633C, 0xFFDDA0, 0x86302C, 0x0A3A46, 0xFFFFFF, UnitPoint(x: 0.82, y: 0.54))
        case .sunrise:
            self.init(0xF7B9A5, 0xFCD9A0, 0xFFF6D6, 0xE07A6B, 0x23606B, 0x40181A, UnitPoint(x: 0.17, y: 0.56))
        case .day:
            self.init(0x67B7E6, 0xA6DAF0, 0xFFE58A, 0x57A268, 0x185846, 0x0D2C3F, UnitPoint(x: 0.85, y: 0.50))
        case .sunset:
            self.init(0xFFBD4A, 0xFF9A4D, 0xFFF0BD, 0xE8513F, 0x0D5263, 0x3A1710, UnitPoint(x: 0.82, y: 0.54))
        case .night:
            self.init(0x10263F, 0x1A3B58, 0xF4ECD2, 0x23596B, 0x0A1F2F, 0xFFFFFF, UnitPoint(x: 0.84, y: 0.48))
        }
    }

    private init(_ sky: UInt32, _ horizon: UInt32, _ sun: UInt32, _ hill: UInt32, _ ground: UInt32, _ title: UInt32, _ sunAt: UnitPoint) {
        self.sky = Color(rgb: sky); self.horizon = Color(rgb: horizon); self.sun = Color(rgb: sun)
        self.hill = Color(rgb: hill); self.ground = Color(rgb: ground); self.title = Color(rgb: title)
        self.sunAt = sunAt
    }
}

/// Colors for buttons and for the pages without a landscape, one set for each part of the day.
struct SkyAccents {
    /// Quick Sift's background and the hill along its bottom. Dark enough for white text.
    let stage, stageHill: Color
    /// The main button, with dark text on it.
    let button: Color
    /// Links, icons and smaller filled buttons on white.
    let link: UInt32
    /// The same in Dark Mode: light enough to read on black, and a deeper one to put white text on.
    let linkOnDark, fillOnDark: UInt32

    init(_ phase: SkyPhase) {
        switch phase {
        case .sunrise: self.init(0x8E4257, 0x6C2D45, 0xFFB09A, 0xA8405A, 0xFFA3B1, 0xB1576F)
        case .day: self.init(0x17557F, 0x103F61, 0xFFD84D, 0x1B6CA8, 0x7CC4F0, 0x2A78B0)
        case .sunset: self.init(0x9A3B2B, 0x74271F, 0xFFB648, 0xB0461C, 0xFFA066, 0xB7582B)
        case .night: self.init(0x14304D, 0x0B1F34, 0x9AD4F2, 0x24557F, 0x9AD4F2, 0x3979A6)
        }
    }

    private init(_ stage: UInt32, _ stageHill: UInt32, _ button: UInt32, _ link: UInt32, _ linkOnDark: UInt32, _ fillOnDark: UInt32) {
        self.stage = Color(rgb: stage); self.stageHill = Color(rgb: stageHill); self.button = Color(rgb: button)
        self.link = link; self.linkOnDark = linkOnDark; self.fillOnDark = fillOnDark
    }
}

/// Quick Sift's background: one flat color with a hill along the bottom.
struct SkyStage: View {
    let phase: SkyPhase
    /// Which edges of the window to run under.
    var edges = Edge.Set.all

    var body: some View {
        let accents = SkyAccents(phase)
        ZStack {
            accents.stage
            Ridge(start: 0.80, dips: [(0.22, 0.70, 0.46, 0.71, 1, 0.82)]).fill(accents.stageHill)
        }
        .ignoresSafeArea(edges: edges)
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    /// The part of the day the app is colored for. Set once at the top, so everything changes together.
    @Entry var skyPhase: SkyPhase = .day
}

/// The landscape at the top of the home screen. Its bottom edge is all `ground`, so text can carry on below it.
struct SkyScene: View {
    let phase: SkyPhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var risen = false

    var body: some View {
        let palette = SkyPalette(phase, dark: colorScheme == .dark)
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                palette.sky
                palette.horizon.frame(height: h * 0.6).offset(y: h * 0.4)
                if phase == .night { stars(w, h) }
                Circle().fill(palette.sun)
                    .frame(width: 84, height: 84)
                    .position(x: w * palette.sunAt.x, y: h * palette.sunAt.y + (risen || reduceMotion ? 0 : 26))
                    .animation(.easeOut(duration: 0.9), value: risen)
                Ridge(start: 0.70, dips: [(0.16, 0.56, 0.30, 0.56, 0.46, 0.67), (0.59, 0.56, 0.79, 0.54, 1, 0.68)]).fill(palette.hill)
                Ridge(start: 0.85, dips: [(0.23, 0.74, 0.49, 0.74, 1, 0.87)]).fill(palette.ground)
            }
        }
        .clipped()
        .onAppear { risen = true }
        .accessibilityHidden(true)
    }

    private func stars(_ w: CGFloat, _ h: CGFloat) -> some View {
        Canvas { context, _ in
            let spots: [(Double, Double, Double)] = [
                (0.07, 0.47, 1.6), (0.15, 0.36, 1.1), (0.24, 0.50, 1.2), (0.33, 0.30, 1.5), (0.45, 0.24, 1.0), (0.52, 0.33, 1.3),
                (0.62, 0.21, 1.6), (0.71, 0.33, 1.0), (0.94, 0.36, 1.2), (0.36, 0.19, 1.1), (0.76, 0.22, 1.2), (0.05, 0.39, 1.0),
            ]
            for (x, y, r) in spots {
                context.fill(Path(ellipseIn: CGRect(x: x * w - r, y: y * h - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.85)))
            }
        }
    }
}

/// A rolling hill line, filled down to the bottom. Points are shares of the shape's size.
private struct Ridge: Shape {
    let start: Double
    let dips: [(Double, Double, Double, Double, Double, Double)]

    func path(in r: CGRect) -> Path {
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        var p = Path()
        p.move(to: at(0, start))
        for d in dips { p.addCurve(to: at(d.4, d.5), control1: at(d.0, d.1), control2: at(d.2, d.3)) }
        p.addLine(to: at(1, 1)); p.addLine(to: at(0, 1)); p.closeSubpath()
        return p
    }
}
