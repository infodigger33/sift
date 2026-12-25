import SwiftUI
import SiftCore

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                header
                statusCard
                if model.analyzedCount > 0 {
                    Text("What Sift found").font(.title2.bold()).padding(.top, 4)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                        let dupExtras = model.extras(in: model.duplicates)
                        card("Duplicates", "square.on.square", .blue, count: dupExtras.count, unit: dupExtras.count == 1 ? "extra copy" : "extra copies",
                             bytes: model.bytes(of: dupExtras), detail: model.phase == .analyzing ? "Grouped when the scan finishes" : model.count(model.duplicates.count, "group"), target: .duplicates)
                        let videoExtras = model.extras(in: model.videoDuplicates)
                        card("Duplicate Videos", "video.fill", .orange, count: videoExtras.count, unit: videoExtras.count == 1 ? "extra copy" : "extra copies",
                             bytes: model.bytes(of: videoExtras), detail: model.phase == .analyzing ? "Grouped when the scan finishes" : model.count(model.videoDuplicates.count, "group"), target: .videoDuplicates)
                        if model.settings.findSimilar {
                            let simExtras = model.extras(in: model.similar)
                            card("Similar Shots", "square.stack.3d.down.right", .indigo, count: model.similar.count, unit: "series",
                                 bytes: model.bytes(of: simExtras), detail: model.phase == .analyzing ? "Grouped when the scan finishes" : model.count(simExtras.count, "extra photo"), target: .similar)
                        }
                        ForEach(JunkKind.allCases) { kind in
                            let ids = model.junk[kind] ?? []
                            card(kind.title, kind.symbol, color(kind), count: ids.count, unit: ids.count == 1 ? "photo" : "photos",
                                 bytes: model.bytes(of: ids), detail: nil, target: .junk(kind))
                        }
                        card("Screenshots", "camera.viewfinder", .teal, count: model.screenshots.count, unit: "screenshots",
                             bytes: model.bytes(of: model.screenshots), detail: nil, target: .screenshots)
                        card("Receipts & Documents", "doc.text.viewfinder", .brown, count: model.utility.count, unit: model.utility.count == 1 ? "photo" : "photos",
                             bytes: model.bytes(of: model.utility), detail: nil, target: .utility)
                    }
                }
                tips
            }
            .padding(Layout.pagePadding)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Overview")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Clean up your library").font(.largeTitle.bold())
            Text("Sift checks every photo for duplicates, screenshots and accidental shots. You review everything before anything is deleted.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var statusCard: some View {
        Group {
            HStack(alignment: .center, spacing: 16) {
                Image(systemName: model.phase == .analyzing ? "sparkle.magnifyingglass" : (model.pendingCount == 0 && model.analyzedCount > 0 ? "checkmark.seal.fill" : "photo.on.rectangle.angled"))
                    .font(.system(size: 34))
                    .foregroundStyle(model.pendingCount == 0 && model.analyzedCount > 0 ? .green : .accentColor)
                    .frame(width: 48)
                VStack(alignment: .leading, spacing: 6) {
                    switch model.phase {
                    case .analyzing:
                        Text(model.progress.step + "…").font(.headline)
                        ProgressView(value: model.progress.fraction)
                        HStack {
                            Text("\(model.progress.done.formatted()) of \(model.progress.total.formatted())").monospacedDigit()
                            if let left = model.progress.remaining { Text("· about \(Format.duration(left)) left") }
                            if model.progress.failed > 0 { Text("· \(model.progress.failed.formatted()) couldn't load").foregroundStyle(.orange) }
                        }
                        .font(.callout).foregroundStyle(.secondary)
                        Text("You can look around while this runs. Stopping is safe: progress is saved.")
                            .font(.caption).foregroundStyle(.secondary)
                    case .loading, .grouping:
                        Text(model.phase == .loading ? "Reading your library…" : "Finding duplicates…").font(.headline)
                        ProgressView().progressViewStyle(.linear)
                    case .idle:
                        if model.analyzedCount == 0 {
                            Text("Ready to scan \(model.count(model.libraryCount, "item"))").font(.headline)
                            Text("The first scan takes a while on a big library (roughly 10 minutes for 80,000 photos on a recent Mac, longer if previews have to come from iCloud). Later scans only look at new photos.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else if model.pendingCount > 0 {
                            Text("\(model.pendingCount.formatted()) \(model.pendingCount == 1 ? "item" : "items") not analyzed yet").font(.headline)
                            Text("\(model.analyzedCount.formatted()) of \(model.libraryCount.formatted()) analyzed. Scan to finish the rest.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else if model.upgradeCount > 0 {
                            Text("Sift can now spot blurry shots and copies better").font(.headline)
                            Text("Scan to take a second look at your library. It's much quicker than the first scan.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else {
                            Text("All \(model.count(model.libraryCount, "item")) checked").font(.headline)
                            if let last = model.lastScan {
                                Text("Last scan \(last.formatted(.relative(presentation: .named)))").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Spacer()
                if model.phase == .analyzing {
                    Button("Stop") { model.stopScan() }.controlSize(.large)
                } else {
                    Button(model.analyzedCount == 0 ? "Start Scan" : (model.pendingCount > 0 ? "Continue Scan" : "Scan Again")) { model.scan() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(model.isBusy)
                }
            }
        }
        .card()
    }

    private func card(_ title: String, _ symbol: String, _ color: Color, count: Int, unit: String, bytes: Int64,
                      detail: String?, target: SidebarItem) -> some View {
        Button { model.selection = target } label: {
            VStack(alignment: .leading, spacing: 10) {
                // Icon and chevron on top, the title on its own full-width line (iOS widget style).
                HStack(alignment: .center) {
                    IconTile(symbol: symbol, color: color, size: 30)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.85)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(count.formatted()).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(unit).foregroundStyle(.secondary).lineLimit(1)
                }
                Text([detail, bytes > 0 ? Format.bytes(bytes) : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .frame(minHeight: 14, alignment: .top)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            .contentShape(RoundedRectangle(cornerRadius: Layout.cardRadius))
        }
        .buttonStyle(.plain)
    }

    private func color(_ kind: JunkKind) -> Color { kind.color }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How it works").font(.headline)
                .padding(.bottom, 2)
            Group {
                Text("• **Click** a photo to mark it for deletion. Click again to unmark. Hover and click ⤢ (or press Space) for a large preview.")
                Text("• Marked photos collect in **Marked for Deletion**. Nothing is deleted until you press Delete and confirm.")
                Text("• Deleted photos go to **Recently Deleted** in Photos for 30 days. If you'd rather delete in Photos yourself, use **Add to Album** instead.")
                Text("• Use **Not Duplicates** in a group's ••• menu, or right-click a photo and choose **Not Junk**, to hide something for good. Settings → **Reset Hidden Items** brings it back.")
            }
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
