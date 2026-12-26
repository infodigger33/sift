import SwiftUI
import Photos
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

/// Space between a page's contents and the edge of the screen. The same on every page, and the same as the
/// buttons in the top bar use, so everything lines up down both sides.
let pageMargin: CGFloat = 16

extension Color {
    /// For links and icons, in the color of the time of day. Lighter in Dark Mode so it stays readable.
    static func siftTint(_ phase: SkyPhase) -> Color { tints[phase]! }
    /// For switches and filled buttons, which carry white.
    static func siftFill(_ phase: SkyPhase) -> Color { fills[phase]! }

    // Made once: a new dynamic color each time would count as a change and redraw everything.
    private static let tints = byPhase(dark: \.linkOnDark), fills = byPhase(dark: \.fillOnDark)
    private static func byPhase(dark: KeyPath<SkyAccents, UInt32>) -> [SkyPhase: Color] {
        Dictionary(uniqueKeysWithValues: SkyPhase.allCases.map { phase in
            let accents = SkyAccents(phase), light = UIColor(Color(rgb: accents.link)), dark = UIColor(Color(rgb: accents[keyPath: dark]))
            return (phase, Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light }))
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
        case .marked, .overview:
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

/// The home screen: a landscape that follows the time of day, one clear total, and the sections below.
struct HomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.skyPhase) private var phase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var scrolledPastHero = false
    @State private var showEmpty = false

    private static let sections: [SidebarItem] =
        [.duplicates, .videoDuplicates, .similar] + JunkKind.allCases.map { .junk($0) } + [.screenshots, .utility]

    var body: some View {
        TimelineView(.everyMinute) { _ in
            let infos = Self.sections.map { (item: $0, info: SectionInfo($0, model: model)) }
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        HomeHero(phase: phase, topInset: geo.safeAreaInsets.top, next: infos.first { $0.info.count > 0 }?.item)
                        VStack(alignment: .leading, spacing: 0) {
                            ScanNotice()
                            sectionList(infos)
                        }
                        .frame(maxWidth: 700)
                        .padding(.horizontal, pageMargin)
                        .padding(.bottom, 24)
                    }
                    .animation(.easeInOut(duration: 0.8), value: phase)
                }
                .ignoresSafeArea(edges: .top)
                // Once the photos scroll under it, the top bar takes the color of the ground instead of a gray frost.
                .scrollEdgeEffectHidden(true, for: .top)
                .overlay(alignment: .top) {
                    SkyPalette(phase, dark: colorScheme == .dark).ground
                        .frame(height: geo.safeAreaInsets.top + 4)
                        .opacity(scrolledPastHero ? 1 : 0)
                        .ignoresSafeArea(edges: .top)
                        .allowsHitTesting(false)
                }
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 110 } action: { _, past in
                    withAnimation(.easeOut(duration: 0.2)) { scrolledPastHero = past }
                }
            }
            // The clock, battery and button match the sky behind them. It is dark at night and in Dark Mode.
            .toolbarColorScheme(scrolledPastHero || phase == .night || colorScheme == .dark ? .dark : .light, for: .navigationBar)
        }
        .navigationTitle("Sift")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: SidebarItem.self) { SectionScreen(item: $0) }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Sift").font(.headline).foregroundStyle(.white).opacity(scrolledPastHero ? 1 : 0).accessibilityHidden(true)
            }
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

    @ViewBuilder
    private func sectionList(_ infos: [(item: SidebarItem, info: SectionInfo)]) -> some View {
        let found = infos.filter { $0.info.count > 0 }, empty = infos.filter { $0.info.count == 0 }
        ForEach(found, id: \.item) { entry in
            NavigationLink(value: entry.item) {
                SectionRow(info: entry.info, asset: model.cover(of: entry.item).flatMap(model.asset))
            }
            .buttonStyle(.plain)
            if entry.item != found.last?.item { Divider().padding(.leading, textSize.isAccessibilitySize ? 0 : 62) }
        }
        if model.analyzedCount > 0 && !empty.isEmpty {
            if !found.isEmpty { Divider() }
            Button { withAnimation(.snappy) { showEmpty.toggle() } } label: {
                HStack {
                    Text("\(SectionInfo.plural(empty.count, "section")) with nothing to clear")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showEmpty ? 90 : 0))
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityValue(showEmpty ? "Expanded" : "Collapsed")
            if showEmpty {
                ForEach(empty, id: \.item) { entry in
                    NavigationLink(value: entry.item) {
                        HStack(spacing: 14) {
                            Image(systemName: entry.info.symbol).frame(width: 48)
                            Text(entry.info.title)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
                }
            }
        }
        if model.phase == .idle && model.analyzedCount > 0 {
            Text(footnote).font(.footnote).foregroundStyle(.secondary).padding(.top, 12)
        }
    }

    private var footnote: String {
        var parts = ["\(SectionInfo.plural(model.analyzedCount, "item")) checked\(model.lastScan.map { ", last scan \($0.formatted(.relative(presentation: .named)))" } ?? "")."]
        if !model.screenshots.isEmpty || !model.utility.isEmpty {
            parts.append("The total at the top leaves out screenshots and documents, since many are worth keeping.")
        }
        return parts.joined(separator: " ")
    }
}

private extension AppModel {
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
        case .marked, .overview: return nil
        }
    }

    /// Up to four different photos for the pile: the ones worth keeping from the newest groups.
    var pile: [String] {
        var seen = Set<String>()
        return (duplicates.prefix(4) + similar.prefix(4)).compactMap { keepers(in: $0).first }.filter { seen.insert($0).inserted }.prefix(4).map { $0 }
    }
}

private struct SectionRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let info: SectionInfo
    let asset: PHAsset?

    var body: some View {
        // Very large text needs the width, so the photo goes and the size moves under the name.
        let stacked = textSize.isAccessibilitySize, size = SectionInfo.size(info.bytes)
        HStack(spacing: 14) {
            if !stacked {
                PhoneThumb(asset: asset, points: 48)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(info.title).font(.body.weight(.medium))
                Group {
                    Text("\(info.count.formatted()) \(info.unit)").contentTransition(.numericText())
                    if stacked, let size { Text(size) }
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let size, !stacked {
                Text(size).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The landscape with the photo pile, and the total or scan progress on the ground below it.
private struct HomeHero: View {
    @Environment(AppModel.self) private var model
    @Environment(ViewerState.self) private var viewer
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var bigSize: CGFloat = 44
    let phase: SkyPhase
    let topInset: CGFloat
    let next: SidebarItem?

    var body: some View {
        let palette = SkyPalette(phase, dark: colorScheme == .dark)
        VStack(spacing: 0) {
            SkyScene(phase: phase)
                .frame(height: topInset + 212)
                .overlay(alignment: .bottom) { PhotoPile(ids: model.pile).padding(.bottom, 74) }
                .overlay(alignment: .topLeading) {
                    Text("Sift").font(.largeTitle.bold()).dynamicTypeSize(...DynamicTypeSize.large).foregroundStyle(palette.title)
                        // Centered on the button across from it.
                        .frame(height: 44)
                        .padding(.leading, pageMargin).padding(.top, max(0, topInset - 54))
                        .accessibilityAddTraits(.isHeader)
                }
            message
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.horizontal, pageMargin).padding(.bottom, 22)
                .frame(maxWidth: .infinity)
                .foregroundStyle(.white)
                .background(palette.ground)
        }
        // Pulling the page down shows more sky, not a gap.
        .background(alignment: .top) { palette.sky.frame(height: 900).offset(y: -900) }
    }

    @ViewBuilder private var message: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch model.phase {
            case .loading: busy("Reading your library…")
            case .grouping: busy("Finding duplicates…")
            case .analyzing:
                let p = model.progress
                Text(p.step).font(.title2.bold())
                Text("\(p.done.formatted()) of \(p.total.formatted())").monospacedDigit().contentTransition(.numericText())
                ProgressView(value: p.fraction).tint(SkyAccents(phase).button).padding(.vertical, 6)
                Text(remainingText(p)).font(.footnote).foregroundStyle(.white.opacity(0.85))
            case .idle:
                if model.analyzedCount == 0 && model.pendingCount > 0 {
                    Text(SectionInfo.plural(model.pendingCount, "item") + " to look through").font(.title2.bold())
                    Text("The first scan looks at every photo and video, so it takes a while. Keep your iPhone plugged in. You can leave Sift: the scan keeps going and shows its progress in the Dynamic Island.")
                        .font(.footnote).foregroundStyle(.white.opacity(0.85))
                    Button { BackgroundScan.start(model) } label: { mainLabel("Scan My Library") }.modifier(MainButton())
                } else {
                    total
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var total: some View {
        let ids = model.clearable, bytes = model.bytes(of: ids)
        if ids.isEmpty {
            Text("All clear").font(.system(size: bigSize, weight: .bold))
            Text(next == nil ? "Nothing to clean up right now." : "No copies or accidental photos. Screenshots and documents are below.")
        } else {
            Text(bytes > 0 ? Format.bytes(bytes) : ids.count.formatted())
                .font(.system(size: bigSize, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText()).animation(.snappy, value: bytes)
            Text(bytes > 0 ? "you could clear" : ids.count == 1 ? "item you could clear" : "items you could clear")
        }
        // Groups go through Quick Sift; once those are settled, straight to the next section with something in it.
        if model.hasOpenGroups {
            Button { viewer.tab = .quickSift } label: { mainLabel("Start Sifting") }.modifier(MainButton())
        } else if let next, !ids.isEmpty {
            NavigationLink(value: next) { mainLabel("Start Sifting") }.modifier(MainButton())
        }
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().tint(.white)
            Text(text).font(.title3.bold())
        }
        .padding(.vertical, 12)
    }

    private func mainLabel(_ text: String) -> some View {
        Text(text).font(.headline).foregroundStyle(Color(rgb: 0x2B1408)).frame(maxWidth: .infinity)
    }

    private func remainingText(_ p: ScanProgress) -> String {
        var parts: [String] = []
        if let left = p.remaining { parts.append("About \(Format.duration(left)) left") }
        if p.failed > 0 { parts.append("\(p.failed.formatted()) couldn't be loaded") }
        parts.append("You can leave Sift while it scans")
        return parts.joined(separator: " · ")
    }
}

/// Apple's own glass, tinted for the time of day.
struct MainButton: ViewModifier {
    @Environment(\.skyPhase) private var phase
    var topPadding: CGFloat = 14
    func body(content: Content) -> some View {
        content.buttonStyle(.glassProminent).tint(SkyAccents(phase).button).controlSize(.large).padding(.top, topPadding)
    }
}

/// A loose pile of your photos that lands once, one photo after another.
private struct PhotoPile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false
    let ids: [String]

    private static let places: [(x: CGFloat, y: CGFloat, turn: Double)] = [(5, 6, 4), (-9, -6, -6), (36, 2, 11), (-36, 9, -14)]

    var body: some View {
        ZStack {
            ForEach(Array(ids.enumerated().reversed()), id: \.element) { i, id in
                let place = Self.places[i]
                PhoneThumb(asset: model.asset(id), points: 170, aspect: 4 / 3)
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

/// Shown under the landscape when there are earlier results but something is left to scan.
private struct ScanNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.phase == .idle && model.analyzedCount > 0 {
            if model.pendingCount > 0 {
                notice("\(SectionInfo.plural(model.pendingCount, "item")) not scanned yet",
                       "\(model.analyzedCount.formatted()) of \(model.libraryCount.formatted()) scanned. Stopping is safe: the next scan picks up where it left off.", "Continue")
            } else if model.upgradeCount > 0 {
                notice("Sift can now spot blurry shots and copies better",
                       "Take a second look at your library. It's much quicker than the first scan.", "Scan")
            }
        }
    }

    private func notice(_ title: String, _ detail: String, _ action: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(action) { BackgroundScan.start(model) }.buttonStyle(.glassProminent).skyFill()
            }
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 16)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Routes a home-screen row to its page.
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
