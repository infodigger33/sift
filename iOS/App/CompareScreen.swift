import SwiftUI

/// Two copies on top of each other, full screen.
struct CompareScreen: View {
    @Environment(\.dismiss) private var dismiss
    let session: CompareSession

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Text("Drag the line. Pinch or double-tap to zoom in.")
                    .font(.footnote).foregroundStyle(.secondary)
                CompareContent(session: session)
            }
            .padding(.horizontal, pageMargin)
            .padding(.bottom, 12)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .navigationTitle("Compare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "xmark") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }
}
