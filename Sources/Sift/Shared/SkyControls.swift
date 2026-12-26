import SwiftUI
import SiftCore

extension Color {
    /// One color for light mode and one for Dark Mode.
    init(light: Color, dark: Color) {
        #if canImport(AppKit)
        let light = NSColor(light), dark = NSColor(dark)
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
        #else
        let light = UIColor(light), dark = UIColor(dark)
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
        #endif
    }
}

extension Color {
    /// For links and icons, in the color of the time of day. Lighter in Dark Mode so it stays readable.
    static func siftTint(_ phase: SkyPhase) -> Color { tints[phase]! }
    /// For switches and filled buttons, which carry white.
    static func siftFill(_ phase: SkyPhase) -> Color { fills[phase]! }

    // Made once: a new dynamic color each time would count as a change and redraw everything.
    private static let tints = byPhase(dark: \.linkOnDark), fills = byPhase(dark: \.fillOnDark)
    private static func byPhase(dark: KeyPath<SkyAccents, UInt32>) -> [SkyPhase: Color] {
        Dictionary(uniqueKeysWithValues: SkyPhase.allCases.map { phase in
            let accents = SkyAccents(phase), light = Color(rgb: accents.link), dark = Color(rgb: accents[keyPath: dark])
            return (phase, Color(light: light, dark: dark))
        })
    }
}

extension View {
    /// Colors a switch or filled button for the time of day.
    func skyFill() -> some View { modifier(SkyFill()) }
}

private struct SkyFill: ViewModifier {
    @Environment(\.skyPhase) private var phase
    func body(content: Content) -> some View { content.tint(.siftFill(phase)) }
}

/// Apple's own glass, tinted for the time of day.
struct MainButton: ViewModifier {
    @Environment(\.skyPhase) private var phase
    var topPadding: CGFloat = 14
    func body(content: Content) -> some View {
        content.buttonStyle(.glassProminent).tint(SkyAccents(phase).button).controlSize(.large).padding(.top, topPadding)
    }
}
