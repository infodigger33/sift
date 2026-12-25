import SwiftUI
import SiftCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            row("Overview", "square.grid.2x2.fill", .accentColor, 0, .overview)

            Section("Duplicates") {
                row("Duplicates", "square.on.square.fill", .blue, model.extras(in: model.duplicates).count, .duplicates)
                row("Duplicate Videos", "video.fill", .orange, model.extras(in: model.videoDuplicates).count, .videoDuplicates)
                if model.settings.findSimilar {
                    row("Similar Shots", "square.stack.3d.down.right.fill", .indigo, model.similar.count, .similar, countIsGroups: true)
                }
            }

            Section("Accidental Photos") {
                ForEach(JunkKind.allCases) { kind in
                    row(kind.title, kind.symbol, kind.color, model.junk[kind]?.count ?? 0, .junk(kind))
                }
            }

            Section("Other") {
                row("Screenshots", "camera.viewfinder", .teal, model.screenshots.count, .screenshots)
                row("Receipts & Documents", "doc.text.fill", .brown, model.utility.count, .utility)
            }

            Section("Review") {
                Label {
                    HStack {
                        Text("Marked for Deletion")
                        Spacer()
                        if !model.marked.isEmpty {
                            Text(model.marked.count.formatted())
                                .font(.caption.monospacedDigit().bold())
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(.red, in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                } icon: { IconTile(symbol: "trash.fill", color: .red, size: 20) }
                .tag(SidebarItem.marked)
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, _ symbol: String, _ color: Color, _ count: Int, _ tag: SidebarItem, countIsGroups: Bool = false) -> some View {
        Label {
            HStack {
                Text(title).lineLimit(1)
                Spacer()
                if count > 0 {
                    Text(count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                        .help(countIsGroups ? "\(count) groups" : "\(count) photos")
                }
            }
        } icon: { IconTile(symbol: symbol, color: color, size: 20) }
        .tag(tag)
    }
}
