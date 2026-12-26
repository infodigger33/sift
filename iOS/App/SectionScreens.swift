import SwiftUI
import SiftCore

// MARK: - Duplicate and similar groups

enum GroupSort: String, CaseIterable, Identifiable {
    case newest = "Newest First", oldest = "Oldest First", largest = "Largest First", smallest = "Smallest First", mostCopies = "Most Copies"
    var id: String { rawValue }
}

struct ClusterScreen: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem
    @State private var sort: GroupSort = .newest

    private var clusters: [PhotoCluster] {
        switch item {
        case .duplicates: return model.duplicates
        case .videoDuplicates: return model.videoDuplicates
        default: return model.similar
        }
    }

    private var isDuplicates: Bool { item != .similar }

    var body: some View {
        let info = SectionInfo(item, model: model)
        let list = sorted(clusters)
        let empty = EmptyPage(title: model.isBusy ? "Still working…" : "Nothing found", symbol: info.symbol,
                              text: model.pendingCount > 0 ? "Scan your library to find these." : "Your library looks clean here.")
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text(explanation).font(.subheadline).foregroundStyle(.secondary)
                if list.isEmpty {
                    empty.inline
                } else {
                    Text(info.detail)
                        .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    ForEach(list) { PhoneClusterCard(cluster: $0) }
                }
            }
            .padding(.horizontal, pageMargin)
            .padding(.bottom, 24)
            // Any larger and the explanation alone fills the screen.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .overlay { if list.isEmpty { empty } }
        .navigationTitle(info.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $sort) {
                        ForEach(GroupSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if isDuplicates {
                        Picker("Which Copy to Keep", selection: Binding(get: { model.settings.keepRule },
                                                                        set: { model.settings.keepRule = $0 })) {
                            ForEach(KeepRule.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                    Section {
                        Button("Mark All Except Best", systemImage: "checkmark.circle") { model.markExtras(in: list) }
                        Button("Unmark All Here", systemImage: "arrow.uturn.backward") {
                            model.setMarked(list.flatMap(\.memberIDs), false)
                        }
                    }
                } label: {
                    Label("Options", systemImage: "ellipsis")
                }
            }
        }
    }

    private var explanation: String {
        switch item {
        case .duplicates: return "The same picture saved more than once, including re-saved copies from a Google Photos import. Sift compares them up close, so look-alike screenshots stay out. The copy to keep is outlined in green; tap the others to mark them."
        case .videoDuplicates: return "The same video saved more than once, at the same length. The copy to keep is outlined in green."
        default: return "Series of nearly the same shot. Sift compares faces, open eyes, sharpness and light, and outlines the best one in green, or several when a longer series has different good moments."
        }
    }

    private func sorted(_ list: [PhotoCluster]) -> [PhotoCluster] {
        func date(_ c: PhotoCluster) -> Date { c.memberIDs.compactMap { model.item($0)?.created }.max() ?? .distantPast }
        switch sort {
        case .newest: return list
        case .oldest: return list.reversed()
        case .largest: return list.sorted { model.bytes(of: $0.memberIDs) > model.bytes(of: $1.memberIDs) }
        case .smallest: return list.sorted { model.bytes(of: $0.memberIDs) < model.bytes(of: $1.memberIDs) }
        case .mostCopies: return list.sorted { $0.memberIDs.count == $1.memberIDs.count ? date($0) > date($1) : $0.memberIDs.count > $1.memberIDs.count }
        }
    }
}

struct PhoneClusterCard: View {
    @Environment(AppModel.self) private var model
    @Environment(ViewerState.self) private var viewer
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .title3) private var iconWidth: CGFloat = 23.5
    /// Wider with very large text, so the ovals under a photo don't pile up one per line.
    private var tileWidth: CGFloat { textSize.isAccessibilitySize ? 220 : 150 }
    let cluster: PhotoCluster

    var body: some View {
        let keep = Set(model.keepers(in: cluster))
        let ids = model.arranged(cluster)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    // Together as tall as the round button beside them.
                    Text(model.groupTitle(ids)).font(.title3.weight(.semibold))
                    Text(model.groupSubtitle(cluster))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 8)
                Button { viewer.compare = CompareSession(cluster, model: model) } label: {
                    Image(systemName: "square.split.2x1").frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Compare")
                Menu {
                    if model.isKeeperOverridden(cluster) {
                        Button("Go Back to Sift's Suggestion", systemImage: "arrow.uturn.backward") { model.resetKeeper(in: cluster) }
                    }
                    Button(cluster.kind == .duplicate ? "Not Duplicates – Hide Group" : "Not Similar – Hide Group",
                           systemImage: "eye.slash") { model.dismissCluster(cluster) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
            }

            let tags = groupTags(ids)
            if !tags.isEmpty {
                WrapLayout(spacing: 6) { ForEach(tags, id: \.text) { PhoneTag(text: $0.text, symbol: $0.symbol, color: $0.color) } }
            }

            // Flush with the title above, and centered on the text when it takes two lines.
            HStack(spacing: 8) {
                Image(systemName: model.isKeeperOverridden(cluster) ? "hand.point.up.left.fill" : "checkmark.seal.fill")
                    .font(.title3).foregroundStyle(.green)
                    // The seal has a sliver of space around it.
                    .padding(.leading, -1.5)
                    // Both icons take the same room, so the text starts at the same place on every card.
                    .frame(minWidth: iconWidth, alignment: .leading)
                    .accessibilityHidden(true)
                Text(model.keepSummary(cluster)).fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(ids, id: \.self) { id in
                        VStack(alignment: .leading, spacing: 5) {
                            PhoneTile(id: id, list: ids, points: tileWidth, cornerRadius: 12, isKeeper: keep.contains(id), cluster: cluster)
                                .frame(width: tileWidth)
                            FittingDate(date: model.item(id)?.created)
                                .font(.caption2)
                            CopyTags(facts: model.facts(id, in: cluster))
                        }
                        .frame(width: tileWidth, alignment: .leading)
                    }
                }
            }
            .scrollClipDisabled()

            HStack(spacing: 10) {
                Button { model.setMarked(ids, false) } label: { Text("Keep All").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
                Button {
                    model.setMarked(keep, false)
                    model.markExtras(in: [cluster])
                } label: { Text(textSize.isAccessibilitySize ? "Keep Best" : "Keep Best Only").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).skyFill()
            }
            .controlSize(.regular)
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        // Photos scrolled sideways stop at the card's edge.
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func groupTags(_ ids: [String]) -> [(text: String, symbol: String?, color: Color)] {
        var out: [(text: String, symbol: String?, color: Color)] = []
        if cluster.kind == .duplicate && cluster.spread < 0.08 { out.append(("Identical", nil, .blue)) }
        if model.matchedByNameAndLength(cluster) { out.append(("Matched by name & length", "film.stack", .orange)) }
        if cluster.kind == .duplicate, let shift = model.timeZoneShift(ids) { out.append(("\(shift) apart · time zone", "clock", .purple)) }
        if ids.allSatisfy(model.isMarked) { out.append(("All marked", "exclamationmark.triangle.fill", .orange)) }
        return out
    }
}

struct PhoneTag: View {
    let text: String
    var symbol: String? = nil
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol) }
            Text(text)
        }
        .font(.system(size: 10, weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.14), in: Capsule())
    }
}

/// Lays out tags left to right, wrapping onto new lines.
struct WrapLayout: Layout {
    var spacing: CGFloat = 4
    var centered = false

    /// Natural size, but never wider than the row: a long label shortens instead of sticking out.
    private static func size(_ view: LayoutSubview, within width: CGFloat) -> CGSize {
        let natural = view.sizeThatFits(.unspecified)
        return natural.width <= width ? natural : CGSize(width: width, height: view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = Self.size(s, within: width)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        var row: [(view: LayoutSubview, size: CGSize)] = []
        func width(_ row: [(view: LayoutSubview, size: CGSize)]) -> CGFloat {
            row.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(0, row.count - 1))
        }
        func placeRow() {
            var x = bounds.minX + (centered ? (bounds.width - width(row)) / 2 : 0)
            for (view, size) in row { view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size)); x += size.width + spacing }
            y += (row.map(\.size.height).max() ?? 0) + spacing
            row = []
        }
        for s in subviews {
            let size = Self.size(s, within: bounds.width)
            // Half a point of slack, so rounding can't wrap a row that was measured to fit.
            if !row.isEmpty, width(row) + spacing + size.width > bounds.width + 0.5 { placeRow() }
            row.append((s, size))
        }
        placeRow()
    }
}

/// What a page says when there's nothing on it, in the middle of the screen.
struct EmptyPage: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let title: String
    let symbol: String
    let text: String
    /// The page also has an explanation at the top.
    var textAbove = true

    var body: some View {
        if !textAbove || !textSize.isAccessibilitySize {
            message
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The middle of the whole screen, not of the space between the bars.
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    /// Very large text could run into the explanation, so there it goes below it instead.
    var inline: some View { Inline(page: self) }

    private var message: some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(text))
            .fixedSize(horizontal: false, vertical: true)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private struct Inline: View {
        @Environment(\.dynamicTypeSize) private var textSize
        let page: EmptyPage
        var body: some View { if textSize.isAccessibilitySize { page.message.padding(.top, 24) } }
    }
}

// MARK: - Photo lists

struct GridScreen: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem
    @State private var sort: PhotoSort? = nil   // nil: most obvious first (accidental) or newest (others)

    private var base: [String] {
        switch item {
        case .junk(let kind): return model.junk[kind] ?? []
        case .screenshots: return model.screenshots
        default: return model.utility
        }
    }

    private var kind: JunkKind? { if case .junk(let k) = item { return k } else { return nil } }

    var body: some View {
        let info = SectionInfo(item, model: model)
        let ids = sort.map { model.sorted(base, by: $0) } ?? base
        let unmarked = ids.filter { !model.isMarked($0) }
        let empty = EmptyPage(title: "Nothing here", symbol: info.symbol,
                              text: model.pendingCount > 0 ? "Scan your library to find these." : "Nothing at this setting.")
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    if let kind {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Sensitivity").font(.footnote.weight(.semibold))
                            Slider(value: Binding(get: { model.settings.sensitivity(for: kind) },
                                                  set: { model.settings.sensitivity[kind.rawValue] = $0 }),
                                   in: 0...1) {
                                Text("Sensitivity")
                            } minimumValueLabel: {
                                Text("Obvious").font(.caption2)
                            } maximumValueLabel: {
                                Text("More").font(.caption2)
                            }
                        }
                    }
                    if !ids.isEmpty {
                        Text(SectionInfo.join("\(ids.count.formatted()) \(info.unit)", SectionInfo.size(model.bytes(of: ids))))
                            .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, pageMargin)

                if ids.isEmpty {
                    empty.inline
                } else {
                    PhoneGrid(ids: ids,
                              badge: kind.map { k in { id in model.score(id).map { "\(Int(($0[k] * 100).rounded()))%" } } },
                              onDismiss: kind == nil ? nil : { model.dismissJunk([$0]) })
                }
            }
            .padding(.bottom, 24)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .overlay { if ids.isEmpty { empty } }
        .navigationTitle(info.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $sort) {
                        Text(kind == nil ? "Newest First" : "Most Obvious First").tag(PhotoSort?.none)
                        ForEach(PhotoSort.allCases.filter { kind != nil || $0 != .newest }) {
                            Text($0.rawValue).tag(PhotoSort?.some($0))
                        }
                    }
                    Section {
                        Button("Mark All (\(unmarked.count.formatted()))", systemImage: "checkmark.circle") { model.markAll(ids) }
                            .disabled(unmarked.isEmpty)
                        Button("Unmark All", systemImage: "arrow.uturn.backward") { model.setMarked(ids, false) }
                            .disabled(unmarked.count == ids.count)
                    }
                } label: {
                    Label("Options", systemImage: "ellipsis")
                }
            }
        }
    }

    private var subtitle: String {
        switch item {
        case .junk(let kind): return kind.explanation + " Tap to mark; press and hold to preview or choose Not Junk."
        case .screenshots: return "Includes screenshots that lost their tag in a Google Photos import. Tap to mark; press and hold to preview."
        default: return "Receipts, documents, whiteboards and other \"utility\" shots. Tap to mark; press and hold to preview."
        }
    }
}

// MARK: - Marked

struct MarkedScreen: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false

    var body: some View {
        let ids = model.sortedByDate(Array(model.marked))
        VStack(spacing: 0) {
            header(ids)
            photos(ids)
        }
        // The header takes the place of the navigation bar, so the title stays put beside the button.
        .toolbarVisibility(.hidden, for: .navigationBar)
        .overlay { if ids.isEmpty { nothingMarked } }
        .navigationTitle("Marked")
        .safeAreaInset(edge: .bottom) { deleteButton(ids) }
    }

    private var nothingMarked: EmptyPage {
        EmptyPage(title: "Nothing marked", symbol: "trash",
                  text: "Tap photos in any section to mark them. They show up here to review before you delete them.", textAbove: false)
    }

    /// Stays at the top while the photos scroll.
    private func header(_ ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Marked").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Menu {
                    Button("Add to Album Instead", systemImage: "rectangle.stack.badge.plus") {
                        Task { await model.addMarkedToAlbum() }
                    }
                    Button("Unmark All", systemImage: "arrow.uturn.backward") { model.clearMarks() }
                } label: {
                    Label("Options", systemImage: "ellipsis").labelStyle(.iconOnly).font(.title3).frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(ids.isEmpty || model.isWorking)
            }
            // Like Apple's own top bars, which stop growing here too.
            .dynamicTypeSize(...DynamicTypeSize.large)
            if !ids.isEmpty {
                Text((model.markedElsewhereNote.map { $0 + " " } ?? "") + "Tap a photo to unmark it. Deleted items go to Recently Deleted in Photos for 30 days.")
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .padding(.horizontal, pageMargin)
        .padding(.bottom, 12)
    }

    private func photos(_ ids: [String]) -> some View {
        ScrollView {
            PhoneGrid(ids: ids).padding(.bottom, 24)
        }
    }

    @ViewBuilder private func deleteButton(_ ids: [String]) -> some View {
        if !ids.isEmpty {
            Button(role: .destructive) { confirmDelete = true } label: {
                Group {
                    if model.isWorking { ProgressView() } else {
                        Text("Delete \(model.describe(ids).capitalized) (\(Format.bytes(model.markedBytes)))")
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(model.isWorking)
            .confirmationDialog("Delete \(model.describe(ids))?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete \(model.describe(ids).capitalized)", role: .destructive) { Task { await model.deleteMarked(ids) } }
            } message: {
                Text((model.markedElsewhereNote.map { $0 + "\n\n" } ?? "") + "They move to Recently Deleted in Photos, where you can recover them for 30 days.")
            }
            .onChange(of: confirmDelete) { model.isConfirming = confirmDelete }
            .padding(.horizontal, pageMargin)
            .padding(.bottom, 8)
        }
    }
}

// MARK: - Settings

struct PhoneSettingsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false
    @State private var importing = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Keep", selection: $model.settings.keepRule) {
                    ForEach(KeepRule.allCases) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Which copy to keep")
            } footer: {
                Text(model.settings.keepRule.explanation)
            }

            Section {
                Picker("Matching", selection: $model.settings.matching) {
                    ForEach(MatchingPreset.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Find Similar Shots", isOn: $model.settings.findSimilar).skyFill()
                Toggle("Keep Several from Long Series", isOn: $model.settings.severalBest).skyFill()
                    .disabled(!model.settings.findSimilar)
            } header: {
                Text("Duplicates")
            } footer: {
                Text(model.settings.matching.explanation)
            }

            Section {
                Toggle("Never Mark Favorites", isOn: $model.settings.protectFavorites).skyFill()
                Toggle("Download from iCloud if Needed", isOn: $model.settings.allowNetwork).skyFill()
                Toggle("Include Hidden Photos", isOn: $model.settings.includeHidden).skyFill()
            } header: {
                Text("Scanning")
            } footer: {
                Text("Sift only needs a small preview of each photo. With Optimize iPhone Storage on, some previews come from iCloud.")
            }

            SyncSection()

            Section {
                Button("Import Results from Mac…") { importing = true }
                    .disabled(model.isBusy || model.isScanning)
            } footer: {
                Text("On your Mac, choose Library › Export Results for iPhone and AirDrop the file here. Photos the Mac already checked won't need scanning again.")
            }

            Section {
                Button("Show Hidden Groups and Photos Again") { model.resetDismissed() }
                Button("Clear Scan Results…", role: .destructive) { confirmReset = true }
                    .disabled(model.isBusy)
            } footer: {
                Text("\(model.analyzedCount.formatted()) of \(model.libraryCount.formatted()) items scanned · \(SectionInfo.plural(model.videoCount, "video"))")
            }
        }
        // Any larger and the choices get cut off.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .navigationTitle("Settings")
        .toolbarTitleDisplayMode(.inlineLarge)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            // Copy out of the shared location first: SQLite needs a file it can open directly.
            let local = FileManager.default.temporaryDirectory.appendingPathComponent(AppModel.sharedResultsName)
            let access = url.startAccessingSecurityScopedResource()
            try? FileManager.default.removeItem(at: local)
            let copied = (try? FileManager.default.copyItem(at: url, to: local)) != nil
            if access { url.stopAccessingSecurityScopedResource() }
            guard copied else { model.showToast("Couldn't open that file.", isError: true); return }
            Task {
                await model.importResults(from: local)
                try? FileManager.default.removeItem(at: local)
            }
        }
        .confirmationDialog("Clear scan results?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Clear Results", role: .destructive) { model.resetAnalysis() }
        } message: {
            Text("Your photos aren't touched. Sift will need to scan your library again.")
        }
    }
}

/// Sharing your choices with Sift on the Mac.
private struct SyncSection: View {
    @Environment(AppModel.self) private var model
    @State private var choosing = false

    var body: some View {
        Section {
            if model.sync.isOn {
                LabeledContent("Last Synced") {
                    TimelineView(.periodic(from: .now, by: 15)) { _ in Text(model.sync.lastSyncedText) }
                }
                if let problem = model.sync.problem {
                    Text(problem).foregroundStyle(.orange)
                    Button("Choose Folder Again…") { choosing = true }
                }
                Button("Stop Syncing") { model.setSync(false) }
            } else {
                Button("Sync with Mac…") { choosing = true }
            }
        } header: {
            Text("Mac")
        } footer: {
            Text(model.sync.isOn
                 ? "Your marks, the copies you chose to keep and the groups you hid stay the same on both. Syncing never deletes anything."
                 : "Keeps your marks, the copies you chose to keep and the groups you hid the same on both. Turn on syncing in Sift's settings on your Mac first, then choose the folder named Sift in iCloud Drive here. Your photos aren't shared, only your choices.")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            if let problem = model.sync.use(folder: url) { model.showToast(problem, isError: true) } else { model.setSync(true) }
        }
    }
}
