import SwiftUI
import SiftCore

/// The home page: a landscape that follows the time of day, one clear total, and a card for every section with something in it.
struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.skyPhase) private var phase
    @Environment(\.colorScheme) private var colorScheme
    @State private var scrolledPastHero = false

    private static let sections: [SidebarItem] =
        [.duplicates, .videoDuplicates, .similar] + JunkKind.allCases.map { .junk($0) } + [.screenshots, .utility]

    var body: some View {
        let infos = Self.sections.map { (item: $0, info: SectionInfo($0, model: model)) }
        let found = infos.filter { $0.info.count > 0 }, empty = infos.filter { $0.info.count == 0 }
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    OverviewHero(phase: phase, topInset: geo.safeAreaInsets.top, next: found.first?.item)
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                        ScanNotice()
                        if !found.isEmpty {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 420), spacing: Layout.sectionSpacing, alignment: .top)],
                                      alignment: .leading, spacing: Layout.sectionSpacing) {
                                ForEach(found, id: \.item) { SectionCard(item: $0.item, info: $0.info) }
                            }
                        }
                        if model.analyzedCount > 0 { footnotes(empty: empty.map(\.info.title)) }
                        HowItWorks()
                    }
                    .padding(Layout.pagePadding)
                }
                .animation(.easeInOut(duration: 0.8), value: phase)
            }
            .ignoresSafeArea(edges: .top)
            // Once the cards scroll under it, the toolbar takes the color of the ground instead of a gray frost.
            .scrollEdgeEffectHidden(true, for: .top)
            .overlay(alignment: .top) {
                SkyPalette(phase, dark: colorScheme == .dark).ground
                    .frame(height: geo.safeAreaInsets.top)
                    .opacity(scrolledPastHero ? 1 : 0)
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 170 } action: { _, past in
                withAnimation(.easeOut(duration: 0.2)) { scrolledPastHero = past }
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle("Overview")
    }

    private func footnotes(empty: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !empty.isEmpty && !model.isBusy { Text("Nothing to clear in \(empty.formatted(.list(type: .and))).") }
            if !model.screenshots.isEmpty || !model.utility.isEmpty {
                Text("The total at the top leaves out screenshots and documents, since many are worth keeping.")
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The landscape with the photo pile, and the total or scan progress on the ground below it.
private struct OverviewHero: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let phase: SkyPhase
    let topInset: CGFloat
    let next: SidebarItem?

    var body: some View {
        let palette = SkyPalette(phase, dark: colorScheme == .dark)
        VStack(spacing: 0) {
            SkyScene(phase: phase)
                .frame(height: topInset + 220)
                .overlay(alignment: .bottom) {
                    PhotoPile(ids: model.pile) { AssetThumbnail(asset: model.asset($0), side: nil, pixelHint: 200, aspect: 4 / 3) }
                        .padding(.bottom, 66)
                }
            HStack(alignment: .bottom, spacing: 24) {
                message.frame(maxWidth: .infinity, alignment: .leading)
                action
            }
            .padding(.horizontal, Layout.pagePadding).padding(.bottom, Layout.pagePadding)
            .foregroundStyle(.white)
            // Stops at the sidebar, like the landscape above it.
            .background(palette.ground, ignoresSafeAreaEdges: [])
        }
        // Pulling the page down shows more sky, not a gap.
        .background(alignment: .top) { palette.sky.frame(height: 900).offset(y: -900) }
    }

    @ViewBuilder private var message: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch model.phase {
            case .loading: busy("Reading your library…")
            case .grouping: busy("Finding duplicates…")
            case .analyzing:
                let p = model.progress
                Text(p.step).font(.title2.bold())
                Text("\(p.done.formatted()) of \(p.total.formatted())").monospacedDigit().contentTransition(.numericText())
                ProgressView(value: p.fraction).tint(SkyAccents(phase).button).padding(.vertical, 4)
                Text(remainingText(p)).font(.callout).foregroundStyle(.white.opacity(0.85))
            case .idle:
                if model.analyzedCount == 0 {
                    Text("\(model.count(model.libraryCount, "item")) to look through").font(.title2.bold())
                    Text("The first scan takes a while: roughly 10 minutes for 80,000 photos on a recent Mac, longer if previews have to come from iCloud. Later scans only look at new photos.")
                        .font(.callout).foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: 560, alignment: .leading)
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
            big("All clear")
            Text(next == nil ? "Nothing to clean up right now." : "No copies or accidental photos. Screenshots and documents are below.").font(.title3)
        } else {
            big(bytes > 0 ? Format.bytes(bytes) : ids.count.formatted())
                .contentTransition(.numericText()).animation(.snappy, value: bytes)
            Text(bytes > 0 ? TotalLine.shared.text : ids.count == 1 ? "item you could clear" : "items you could clear").font(.title3)
                // Said plainly out loud, where a joke would leave you guessing what the number is.
                .accessibilityLabel(bytes > 0 ? TotalLines.plain : ids.count == 1 ? "item you could clear" : "items you could clear")
        }
    }

    private func big(_ text: String) -> some View {
        Text(text).font(.system(size: 48, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
            // Large letters have room built in on their left. This puts their edge on the page's margin.
            .padding(.leading, -2)
    }

    @ViewBuilder private var action: some View {
        switch model.phase {
        case .loading, .grouping: EmptyView()
        case .analyzing:
            Button { model.stopScan() } label: { label("Stop") }.buttonStyle(HeroButton(color: SkyAccents(phase).button))
        case .idle:
            if model.analyzedCount == 0 {
                Button { model.scan() } label: { label("Scan My Library") }.buttonStyle(HeroButton(color: SkyAccents(phase).button))
            } else if let next, !model.clearable.isEmpty {
                Button { model.selection = next } label: { label("Start Sifting") }.buttonStyle(HeroButton(color: SkyAccents(phase).button))
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.headline).frame(minWidth: 130)
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
            Text(text).font(.title2.bold())
        }
        .padding(.vertical, 12)
    }

    private func remainingText(_ p: ScanProgress) -> String {
        var parts: [String] = []
        if let left = p.remaining { parts.append("About \(Format.duration(left)) left") }
        if p.failed > 0 { parts.append("\(p.failed.formatted()) couldn't be loaded") }
        parts.append("You can look around while this runs. Stopping is safe.")
        return parts.joined(separator: " · ")
    }
}

/// The one big button. A plain fill, so it keeps its color when another window is in front.
private struct HeroButton: ButtonStyle {
    let color: Color
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color(rgb: 0x2B1408))
            .padding(.horizontal, 24).frame(height: 40)
            .background(color, in: Capsule())
            .brightness(configuration.isPressed ? -0.08 : hovering ? 0.05 : 0)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

/// One section: its newest photo, its name, and how much there is.
private struct SectionCard: View {
    @Environment(AppModel.self) private var model
    @State private var hovering = false
    let item: SidebarItem
    let info: SectionInfo

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
        Button { model.selection = item } label: {
            VStack(alignment: .leading, spacing: 0) {
                AssetThumbnail(asset: model.cover(of: item).flatMap(model.asset), side: nil, pixelHint: 320, aspect: 16 / 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.title).font(.headline)
                    HStack(spacing: 8) {
                        Text("\(info.count.formatted()) \(info.unit)").contentTransition(.numericText())
                        Spacer(minLength: 0)
                        if let size = SectionInfo.size(info.bytes) { Text(size).monospacedDigit() }
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .padding(.horizontal, Layout.cardPadding).padding(.vertical, 12)
            }
            .background(.background.secondary)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.separator.opacity(0.6)) }
            .contentShape(shape)
            .scaleEffect(hovering ? 1.015 : 1)
            .shadow(color: .black.opacity(hovering ? 0.16 : 0), radius: 10, y: 4)
            .animation(.easeOut(duration: 0.18), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// Shown under the landscape when there are earlier results but something is left to scan.
private struct ScanNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.phase == .idle && model.analyzedCount > 0 {
            if model.pendingCount > 0 {
                notice("\(model.count(model.pendingCount, "item")) not scanned yet",
                       "\(model.analyzedCount.formatted()) of \(model.libraryCount.formatted()) scanned. The next scan picks up where the last one stopped.", "Continue Scan")
            } else if model.upgradeCount > 0 {
                notice("Sift can now spot blurry shots and copies better",
                       "Take a second look at your library. It's much quicker than the first scan.", "Scan")
            }
        }
    }

    private func notice(_ title: String, _ detail: String, _ action: String) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action) { model.scan() }.buttonStyle(.borderedProminent).skyFill().controlSize(.large)
        }
        .card()
    }
}

private struct HowItWorks: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How it works").font(.headline)
            row("cursorarrow.click", "**Click** a photo to mark it, and click again to unmark it. Press **Space** for a large preview.")
            row("trash", "Nothing is deleted until you open **Marked for Deletion**, press Delete and confirm.")
            row("arrow.uturn.backward", "Deleted photos stay in **Recently Deleted** in Photos for 30 days.")
            row("eye.slash", "**Not Duplicates** or **Not Junk** hides something for good. Settings can bring it back.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func row(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        IconRow(symbol: symbol) { Text(text) }.font(.callout).foregroundStyle(.secondary)
    }
}
