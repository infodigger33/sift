import SwiftUI
import SiftCore

/// Section colours shared by every page.
extension JunkKind {
    var color: Color {
        switch self {
        case .accidental: return .red
        case .dark: return .gray
        case .blurry: return .orange
        case .blank: return .mint
        case .lowQuality: return .pink
        }
    }
}

/// Title, icon and count of one section, as shown on the home screen.
struct SectionInfo {
    let title: String
    let symbol: String
    let color: Color
    let count: Int
    let unit: String
    let detail: String
    let bytes: Int64

    @MainActor
    init(_ item: SidebarItem, model: AppModel) {
        switch item {
        case .duplicates, .videoDuplicates:
            let clusters = item == .duplicates ? model.duplicates : model.videoDuplicates
            let extras = model.extras(in: clusters)
            self.init(item == .duplicates ? "Duplicates" : "Duplicate Videos",
                      item == .duplicates ? "square.on.square.fill" : "video.fill",
                      item == .duplicates ? .blue : .orange,
                      extras.count, extras.count == 1 ? "extra copy" : "extra copies",
                      Self.join(Self.plural(clusters.count, "group"), Self.size(model.bytes(of: extras))), model.bytes(of: extras))
        case .similar:
            let extras = model.extras(in: model.similar)
            self.init("Similar Shots", "square.stack.3d.down.right.fill", .indigo, model.similar.count,
                      "series", Self.plural(extras.count, "extra photo"), model.bytes(of: extras))
        case .junk(let kind):
            let ids = model.junk[kind] ?? []
            self.init(kind.title, kind.symbol, kind.color, ids.count, ids.count == 1 ? "photo" : "photos",
                      Self.size(model.bytes(of: ids)) ?? "Nothing found", model.bytes(of: ids))
        case .screenshots:
            self.init("Screenshots", "camera.viewfinder", .teal, model.screenshots.count,
                      model.screenshots.count == 1 ? "screenshot" : "screenshots",
                      Self.size(model.bytes(of: model.screenshots)) ?? "Nothing found", model.bytes(of: model.screenshots))
        case .utility:
            self.init("Receipts & Documents", "doc.text.fill", .brown, model.utility.count,
                      model.utility.count == 1 ? "photo" : "photos",
                      Self.size(model.bytes(of: model.utility)) ?? "Nothing found", model.bytes(of: model.utility))
        case .marked, .overview, .quickSift:
            self.init("Marked for Deletion", "trash.fill", .red, model.marked.count,
                      model.marked.count == 1 ? "item" : "items", Self.size(model.markedBytes) ?? "", model.markedBytes)
        }
    }

    static func plural(_ n: Int, _ word: String) -> String { "\(n.formatted()) \(word)\(n == 1 ? "" : "s")" }
    static func size(_ bytes: Int64) -> String? { bytes > 0 ? Format.bytes(bytes) : nil }
    static func join(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }

    private init(_ title: String, _ symbol: String, _ color: Color, _ count: Int, _ unit: String, _ detail: String, _ bytes: Int64) {
        self.title = title; self.symbol = symbol; self.color = color
        self.count = count; self.unit = unit; self.detail = detail; self.bytes = bytes
    }
}

extension AppModel {
    /// Everything Sift suggests clearing. Screenshots, documents and protected favorites are left out.
    var clearable: Set<String> {
        var ids = Set(extras(in: duplicates) + extras(in: videoDuplicates) + extras(in: similar))
        for list in junk.values { ids.formUnion(list) }
        return settings.protectFavorites ? ids.filter { item($0)?.isFavorite != true } : ids
    }

    /// The photo shown beside a section's name.
    func cover(of section: SidebarItem) -> String? {
        switch section {
        case .duplicates: return duplicates.first.flatMap { keepers(in: $0).first }
        case .videoDuplicates: return videoDuplicates.first.flatMap { keepers(in: $0).first }
        case .similar: return similar.first.flatMap { keepers(in: $0).first }
        case .junk(let kind): return junk[kind]?.first
        case .screenshots: return screenshots.first
        case .utility: return utility.first
        case .marked, .overview, .quickSift: return nil
        }
    }

    /// Up to four different photos for the pile: the ones worth keeping from the newest groups.
    var pile: [String] {
        var seen = Set<String>()
        return (duplicates.prefix(4) + similar.prefix(4)).compactMap { keepers(in: $0).first }.filter { seen.insert($0).inserted }.prefix(4).map { $0 }
    }
}

/// A loose pile of your photos that lands once, one photo after another.
struct PhotoPile<Photo: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false
    let ids: [String]
    @ViewBuilder let photo: (String) -> Photo

    private var places: [(x: CGFloat, y: CGFloat, turn: Double)] { [(5, 6, 4), (-9, -6, -6), (36, 2, 11), (-36, 9, -14)] }

    var body: some View {
        ZStack {
            ForEach(Array(ids.enumerated().reversed()), id: \.element) { i, id in
                let place = places[i]
                photo(id)
                    .frame(width: 164)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 7, y: 4)
                    .rotationEffect(.degrees(place.turn))
                    .offset(x: place.x, y: place.y - (landed || reduceMotion ? 0 : 90))
                    .opacity(landed ? 1 : 0)
                    .animation(reduceMotion ? nil : .spring(duration: 0.5, bounce: 0.12).delay(0.08 * Double(ids.count - 1 - i)), value: landed)
            }
        }
        .onChange(of: ids.isEmpty, initial: true) { _, empty in if !empty { landed = true } }
        .accessibilityHidden(true)
    }
}
