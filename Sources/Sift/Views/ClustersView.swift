import SwiftUI
import SiftCore

/// Duplicate groups or similar-shot groups, each with a suggested photo to keep.
struct ClustersView: View {
    @Environment(AppModel.self) private var model
    let kind: ClusterKind
    var videos = false
    @State private var visible = 60
    @State private var sort: Sort = .newest

    enum Sort: String, CaseIterable, Identifiable {
        case newest = "Newest first", oldest = "Oldest first", largest = "Largest first", smallest = "Smallest first", most = "Most copies"
        var id: String { rawValue }
    }

    private var clusters: [PhotoCluster] {
        let base = videos ? model.videoDuplicates : kind == .duplicate ? model.duplicates : model.similar
        switch sort {
        case .newest: return base
        case .oldest: return base.reversed()
        case .largest, .smallest:
            // By the space the group takes up.
            let size = Dictionary(uniqueKeysWithValues: base.map { ($0.id, model.bytes(of: $0.memberIDs)) })
            return base.sorted { sort == .largest ? size[$0.id]! > size[$1.id]! : size[$0.id]! < size[$1.id]! }
        case .most: return base.sorted { $0.memberIDs.count > $1.memberIDs.count }
        }
    }

    private var title: String { videos ? "Duplicate Videos" : kind == .duplicate ? "Duplicates" : "Similar Shots" }

    var body: some View {
        let clusters = self.clusters
        let extras = model.extras(in: clusters)
        let unmarkedExtras = extras.filter { !model.isMarked($0) }
        let anyMarked = clusters.contains { $0.memberIDs.contains(where: model.isMarked) }
        Page {
            PageHeader(title: title,
                       symbol: videos ? "video.fill" : kind == .duplicate ? "square.on.square" : "square.stack.3d.down.right",
                       color: videos ? .orange : kind == .duplicate ? .blue : .indigo,
                       subtitle: videos
                       ? "The same video saved more than once, matched by its length and picture. Re-saved copies (like Google Photos downloads) are usually MP4 instead of the iPhone's MOV, and often smaller. Press Space on a video to play it."
                       : kind == .duplicate
                       ? "The same picture saved more than once, including re-compressed, resized, rotated or converted copies like those from a Google Photos import. Sift compares them up close, so look-alike screenshots stay out. The copy to keep is outlined in green."
                       : "Series of nearly the same shot, taken within a couple of minutes. Sift compares faces, open eyes, sharpness and light, and suggests the best one, or several when a longer series has different good moments. These are different photos, so look before deleting.")
            ActionBar {
                HStack(spacing: 14) {
                    StatLabel(count: clusters.count, unit: kind == .similar ? "series" : clusters.count == 1 ? "group" : "groups")
                    StatLabel(count: extras.count, unit: kind == .similar ? "besides the best" : extras.count == 1 ? "extra copy" : "extra copies", bytes: model.bytes(of: extras))
                }
            } trailing: {
                if kind == .duplicate {
                    @Bindable var model = model
                    Picker("Keep", selection: $model.settings.keepRule) {
                        Text("Keep the original").tag(KeepRule.original)
                        Text("Keep the largest").tag(KeepRule.largest)
                        Text("Keep the earliest date").tag(KeepRule.oldest)
                    }
                    .labelsHidden().fixedSize()
                    .help(model.settings.keepRule.explanation)
                }
                Picker("Sort", selection: $sort) {
                    ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
                Button("Unmark All") { model.setMarked(clusters.flatMap(\.memberIDs), false) }
                    .disabled(!anyMarked)
                Button {
                    model.markExtras(in: clusters)
                } label: {
                    Label("Mark All Except Best (\(unmarkedExtras.count.formatted()))", systemImage: "checkmark.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(unmarkedExtras.isEmpty)
                .help("Marks every photo except the ones outlined in green. Favorites are skipped while Protect Favorites is on.")
            }
            if clusters.isEmpty {
                EmptyState(phase: model.phase, analyzed: model.analyzedCount,
                           message: videos ? "No duplicate videos found." : kind == .duplicate ? "No duplicates found." : "No similar shots found.")
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(clusters.prefix(visible)) { cluster in
                        ClusterCard(cluster: cluster)
                    }
                    if clusters.count > visible {
                        Button("Show More Groups (\((clusters.count - visible).formatted()) left)") { visible += 60 }
                            .controlSize(.large)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .navigationTitle(title)
        .onChange(of: title) { visible = 60 }
    }
}

struct ClusterCard: View {
    @Environment(AppModel.self) private var model
    let cluster: PhotoCluster

    var body: some View {
        let keep = Set(model.keepers(in: cluster))
        let ids = model.arranged(cluster)
        let allMarked = ids.allSatisfy(model.isMarked)
        let side = CGFloat(model.settings.thumbnailSize)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.groupTitle(ids)).font(.headline)
                    Text(model.groupSubtitle(cluster)).font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Button("Keep All") { model.setMarked(ids, false) }
                    Button("Keep Best Only") {
                        model.setMarked(keep, false)
                        model.markExtras(in: [cluster])
                    }
                    .help("Mark every photo except the ones outlined in green")
                    Menu {
                        if model.isKeeperOverridden(cluster) {
                            Button("Go Back to Sift's Suggestion") { model.resetKeeper(in: cluster) }
                        }
                        Button(cluster.kind == .duplicate ? "Not Duplicates – Hide This Group" : "Not Similar – Hide This Group") {
                            model.dismissCluster(cluster)
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 16, height: 16)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.bordered)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More")
                }
                .fixedSize()
            }
            tags(ids, allMarked: allMarked)
            Label {
                Text(model.keepSummary(cluster)).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: model.isKeeperOverridden(cluster) ? "hand.point.up.left.fill" : "checkmark.seal.fill").foregroundStyle(.green)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .help(cluster.kind == .similar ? "Hover a photo and click Keep Too or Don't Keep to change which ones stay."
                                           : "Hover another photo and click Keep This, or right-click it, to keep that one instead.")
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Layout.gridSpacing) {
                    ForEach(ids, id: \.self) { id in
                        PhotoTile(id: id, list: ids, side: side, isKeeper: keep.contains(id), cluster: cluster)
                    }
                }
            }
        }
        .card()
    }

    @ViewBuilder private func tags(_ ids: [String], allMarked: Bool) -> some View {
        let identical = cluster.kind == .duplicate && cluster.spread < 0.08
        let byName = model.matchedByNameAndLength(cluster), shift = cluster.kind == .duplicate ? model.timeZoneShift(ids) : nil
        if identical || byName || shift != nil || allMarked {
            FlowLayout(spacing: 6) {
                if identical { Tag(text: "Identical", color: .blue) }
                if byName {
                    Tag(text: "Matched by name & length", symbol: "film.stack", color: .orange)
                        .help("Photos showed a different preview frame for each copy, so Sift matched them by file name, length and capture time. Play them to check before deleting.")
                }
                if let shift {
                    Tag(text: "\(shift) apart · time zone", symbol: "clock", color: .purple)
                        .help("Same minutes and seconds, different hours: typical of an import with the wrong time zone.")
                }
                if allMarked { Tag(text: "All marked", symbol: "exclamationmark.triangle.fill", color: .orange) }
            }
        }
    }
}

struct EmptyState: View {
    let phase: ScanPhase
    let analyzed: Int
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            if analyzed == 0 {
                Image(systemName: "sparkle.magnifyingglass").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Scan your library first").font(.title3.bold())
                Text("Click Scan in the toolbar. Results show up here as photos are analyzed.").foregroundStyle(.secondary)
            } else if phase != .idle {
                ProgressView()
                Text("Still working…").foregroundStyle(.secondary)
            } else {
                Image(systemName: "checkmark.circle").font(.system(size: 40)).foregroundStyle(.green)
                Text(message).font(.title3.bold())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}
