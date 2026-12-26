import SwiftUI

/// Two copies on top of each other, over the window.
struct CompareSheet: View {
    @Environment(\.dismiss) private var dismiss
    let session: CompareSession

    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Compare").font(.title2.bold())
                Text("Drag the line or press ← →. Double-click or pinch to zoom in.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help("Close (Esc)")
            }
            CompareContent(session: session)
        }
        .padding(16)
    }
}
