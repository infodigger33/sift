import SwiftUI
import SiftCore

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
                      Self.join(Self.plural(clusters.count, "group"), Self.size(model.bytes(of: extras))))
        case .similar:
            let extras = model.extras(in: model.similar)
            self.init("Similar Shots", "square.stack.3d.down.right.fill", .indigo, model.similar.count,
                      "series", Self.plural(extras.count, "extra photo"))
        case .junk(let kind):
            let ids = model.junk[kind] ?? []
            self.init(kind.title, kind.symbol, kind.color, ids.count, ids.count == 1 ? "photo" : "photos",
                      Self.size(model.bytes(of: ids)) ?? "Nothing found")
        case .screenshots:
            self.init("Screenshots", "camera.viewfinder", .teal, model.screenshots.count,
                      model.screenshots.count == 1 ? "screenshot" : "screenshots",
                      Self.size(model.bytes(of: model.screenshots)) ?? "Nothing found")
        case .utility:
            self.init("Receipts & Documents", "doc.text.fill", .brown, model.utility.count,
                      model.utility.count == 1 ? "photo" : "photos",
                      Self.size(model.bytes(of: model.utility)) ?? "Nothing found")
        case .marked, .overview:
            self.init("Marked for Deletion", "trash.fill", .red, model.marked.count,
                      model.marked.count == 1 ? "item" : "items", Self.size(model.markedBytes) ?? "")
        }
    }

    static func plural(_ n: Int, _ word: String) -> String { "\(n.formatted()) \(word)\(n == 1 ? "" : "s")" }
    static func size(_ bytes: Int64) -> String? { bytes > 0 ? Format.bytes(bytes) : nil }
    static func join(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }

    private init(_ title: String, _ symbol: String, _ color: Color, _ count: Int, _ unit: String, _ detail: String) {
        self.title = title; self.symbol = symbol; self.color = color
        self.count = count; self.unit = unit; self.detail = detail
    }
}

struct IconSquare: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

struct HomeScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ScanCard()
                group("Duplicates", [.duplicates, .videoDuplicates, .similar])
                group("Accidental Photos", JunkKind.allCases.map { .junk($0) })
                group("Other", [.screenshots, .utility])
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .navigationTitle("Sift")
        .navigationDestination(for: SidebarItem.self) { SectionScreen(item: $0) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if model.phase == .analyzing {
                    Button("Stop", systemImage: "stop.fill") { model.stopScan() }
                } else {
                    Button("Scan", systemImage: "arrow.clockwise") { BackgroundScan.start(model) }
                        .disabled(model.isBusy)
                }
            }
        }
    }

    private func group(_ title: String, _ items: [SidebarItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold())
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(items, id: \.self) { item in
                    NavigationLink(value: item) { SectionCard(info: SectionInfo(item, model: model)) }
                        .buttonStyle(.plain)
                }
            }
        }
    }
}

struct SectionCard: View {
    let info: SectionInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                IconSquare(symbol: info.symbol, color: info.color)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            Text(info.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(info.count.formatted()).font(.title2.bold()).contentTransition(.numericText())
                Text(info.unit).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(info.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Scan state at the top of the home screen.
struct ScanCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.phase {
            case .loading:
                row("Reading your library…", symbol: "photo.stack", color: .blue) { ProgressView() }
            case .grouping:
                row("Finding duplicates…", symbol: "square.on.square", color: .blue) { ProgressView() }
            case .analyzing:
                let p = model.progress
                row("\(p.step)\n\(p.done.formatted()) of \(p.total.formatted())", symbol: "sparkle.magnifyingglass", color: .blue) {
                    Button("Stop") { model.stopScan() }.buttonStyle(.glass)
                }
                ProgressView(value: p.fraction)
                Text(remainingText(p))
                    .font(.caption).foregroundStyle(.secondary)
            case .idle:
                if model.pendingCount > 0 {
                    row("\(model.pendingCount.formatted()) \(model.pendingCount == 1 ? "item" : "items") not scanned yet",
                        symbol: "sparkle.magnifyingglass", color: .blue) {
                        Button(model.analyzedCount == 0 ? "Scan" : "Continue") { BackgroundScan.start(model) }
                            .buttonStyle(.glassProminent)
                    }
                    Text(model.analyzedCount == 0
                         ? "The first scan looks at every photo and video, so it takes a while. Keep your iPhone plugged in. You can leave Sift: the scan keeps going and shows its progress in the Dynamic Island."
                         : "\(model.analyzedCount.formatted()) of \(model.libraryCount.formatted()) scanned. Stopping is safe: the next scan picks up where it left off.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if model.upgradeCount > 0 {
                    row("Sift can now spot blurry shots and copies better", symbol: "sparkle.magnifyingglass", color: .blue) {
                        Button("Scan") { BackgroundScan.start(model) }.buttonStyle(.glassProminent)
                    }
                    Text("Take a second look at your library. It's much quicker than the first scan.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    row("All \(model.libraryCount.formatted()) items checked", symbol: "checkmark.circle.fill", color: .green) {
                        EmptyView()
                    }
                    Text(model.lastScan.map { "Last scan \($0.formatted(.relative(presentation: .named))). Scan again to check new photos." }
                         ?? "Scan again to check new photos.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func row(_ title: String, symbol: String, color: Color, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 12) {
            IconSquare(symbol: symbol, color: color, size: 36)
            Text(title).font(.headline).monospacedDigit().lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            trailing()
        }
    }

    private func remainingText(_ p: ScanProgress) -> String {
        var parts: [String] = []
        if let left = p.remaining { parts.append("About \(Format.duration(left)) left") }
        if p.failed > 0 { parts.append("\(p.failed.formatted()) couldn't be loaded") }
        parts.append("You can leave Sift while it scans")
        return parts.joined(separator: " · ")
    }
}

/// Routes a home-screen card to its page.
struct SectionScreen: View {
    let item: SidebarItem

    var body: some View {
        switch item {
        case .duplicates, .videoDuplicates, .similar: ClusterScreen(item: item)
        case .junk, .screenshots, .utility: GridScreen(item: item)
        case .marked, .overview: MarkedScreen()
        }
    }
}
