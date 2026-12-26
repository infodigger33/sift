import SwiftUI
import SiftCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.skyPhase) private var phase

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            row("Overview", "sun.horizon", 0, .overview)
            row("Quick Sift", "square.stack.fill", 0, .quickSift)

            Section("Duplicates") {
                row("Duplicates", "square.on.square", model.extras(in: model.duplicates).count, .duplicates)
                row("Duplicate Videos", "video", model.extras(in: model.videoDuplicates).count, .videoDuplicates)
                if model.settings.findSimilar { row("Similar Shots", "square.stack", model.similar.count, .similar) }
            }
            Section("Accidental Photos") {
                ForEach(JunkKind.allCases) { row($0.title, $0.symbol, model.junk[$0]?.count ?? 0, .junk($0)) }
            }
            Section("Other") {
                row("Screenshots", "camera.viewfinder", model.screenshots.count, .screenshots)
                row("Receipts & Documents", "doc.text", model.utility.count, .utility)
            }
            Section("Review") {
                row("Marked for Deletion", "trash", model.marked.count, .marked)
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, _ symbol: String, _ count: Int, _ tag: SidebarItem) -> some View {
        Label { Text(title).lineLimit(1) } icon: { Image(systemName: symbol).foregroundStyle(Color.siftTint(phase)) }
            .badge(count).tag(tag)
    }
}
