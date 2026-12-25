import SwiftUI
import SiftCore

/// Shows at most `limit` items with a "show more" button, so huge lists stay responsive.
struct PagedGrid: View {
    let ids: [String]
    var badge: ((String) -> String?)? = nil
    var dismissTitle: String? = nil
    var onDismiss: ((String) -> Void)? = nil
    @State private var limit = 400

    var body: some View {
        VStack(spacing: 16) {
            PhotoGrid(ids: Array(ids.prefix(limit)), badge: badge, dismissTitle: dismissTitle, onDismiss: onDismiss)
            if ids.count > limit {
                Button("Show More (\((ids.count - limit).formatted()) left)") { limit += 400 }
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Section colours shared by the sidebar, overview and headers.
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

// MARK: - Accidental photos

struct JunkView: View {
    @Environment(AppModel.self) private var model
    let kind: JunkKind
    @State private var sort: PhotoSort? = nil   // nil = most obvious first

    var body: some View {
        let base = model.junk[kind] ?? []
        let ids = sort.map { model.sorted(base, by: $0) } ?? base
        let unmarked = ids.filter { !model.isMarked($0) }
        Page {
            PageHeader(title: kind.title, symbol: kind.symbol, color: kind.color, subtitle: kind.explanation)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text("Sensitivity").font(.callout.weight(.medium)).frame(width: 80, alignment: .leading)
                    Text("Only obvious").font(.caption).foregroundStyle(.secondary).fixedSize()
                    Slider(value: Binding(
                        get: { model.settings.sensitivity(for: kind) },
                        set: { model.settings.sensitivity[kind.rawValue] = $0 }
                    ), in: 0...1)
                    .frame(minWidth: 160, maxWidth: 320)
                    Text("Catch more").font(.caption).foregroundStyle(.secondary).fixedSize()
                    Spacer(minLength: 0)
                }
                Text("Start at the top, where the most obvious ones are. Right-click a photo and choose Not Junk to hide it for good.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .card(padding: 12)

            ActionBar {
                StatLabel(count: ids.count, unit: ids.count == 1 ? "photo" : "photos", bytes: model.bytes(of: ids))
            } trailing: {
                Picker("Sort", selection: $sort) {
                    Text("Most obvious first").tag(PhotoSort?.none)
                    ForEach(PhotoSort.allCases) { Text($0.rawValue).tag(PhotoSort?.some($0)) }
                }
                .labelsHidden().fixedSize()
                Button("Unmark All") { model.setMarked(ids, false) }
                    .disabled(unmarked.count == ids.count)
                Button { model.markAll(ids) } label: { Label("Mark All (\(unmarked.count.formatted()))", systemImage: "checkmark.circle") }
                    .buttonStyle(.borderedProminent)
                    .disabled(unmarked.isEmpty)
            }

            if ids.isEmpty {
                EmptyState(phase: model.phase, analyzed: model.analyzedCount, message: "Nothing here at this sensitivity.")
            } else {
                PagedGrid(ids: ids, badge: { id in
                    model.score(id).map { "\(Int(($0[kind] * 100).rounded()))%" }
                }, dismissTitle: "Not Junk – Hide", onDismiss: { model.dismissJunk([$0]) })
                .id("\(kind)-\(sort?.rawValue ?? "")")
            }
        }
        .navigationTitle(kind.title)
    }
}

// MARK: - Screenshots

struct ScreenshotsView: View {
    @Environment(AppModel.self) private var model
    @State private var age: Age = .all
    @State private var sort: PhotoSort = .newest

    enum Age: String, CaseIterable, Identifiable {
        case all = "All", month = "Older than 1 month", year = "Older than 1 year"
        var id: String { rawValue }
        var cutoff: Date? {
            switch self {
            case .all: return nil
            case .month: return Calendar.current.date(byAdding: .month, value: -1, to: Date())
            case .year: return Calendar.current.date(byAdding: .year, value: -1, to: Date())
            }
        }
    }

    var body: some View {
        let filtered = model.screenshots.filter { id in
            guard let cutoff = age.cutoff else { return true }
            return (model.item(id)?.created ?? .distantPast) < cutoff
        }
        let ids = sort == .newest ? filtered : model.sorted(filtered, by: sort)
        // Sorted by size there are no months to group by.
        let months = sort.bySize ? [] : monthGroups(ids)
        let unmarked = ids.filter { !model.isMarked($0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Layout.sectionSpacing, pinnedViews: [.sectionHeaders]) {
                PageHeader(title: "Screenshots", symbol: "camera.viewfinder", color: .teal,
                           subtitle: "Includes screenshots Photos tagged, plus ones that lost the tag in a Google Photos import (found by filename and screen shape). Duplicate screenshots also appear under Duplicates.")
                ActionBar {
                    StatLabel(count: ids.count, unit: ids.count == 1 ? "screenshot" : "screenshots", bytes: model.bytes(of: ids))
                } trailing: {
                    Picker("Show", selection: $age) { ForEach(Age.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().fixedSize()
                    Picker("Sort", selection: $sort) { ForEach(PhotoSort.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().fixedSize()
                    Button("Unmark All") { model.setMarked(ids, false) }
                        .disabled(unmarked.count == ids.count)
                    Button { model.markAll(ids) } label: { Label("Mark All (\(unmarked.count.formatted()))", systemImage: "checkmark.circle") }
                        .buttonStyle(.borderedProminent)
                        .disabled(unmarked.isEmpty)
                }
                if ids.isEmpty {
                    EmptyState(phase: model.phase, analyzed: model.analyzedCount, message: "No screenshots here.")
                } else if sort.bySize {
                    PagedGrid(ids: ids).id(sort)
                }
                ForEach(months, id: \.title) { month in
                    Section {
                        PagedGrid(ids: month.ids)
                    } header: {
                        let allMarked = month.ids.allSatisfy(model.isMarked)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(month.title).font(.title3.bold())
                            Text(month.ids.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                            Spacer()
                            Button(allMarked ? "Unmark Month" : "Mark Month") { model.setMarked(month.ids, !allMarked) }
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.bar, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .padding(Layout.pagePadding)
        }
        .spaceToPreview()
        .navigationTitle("Screenshots")
    }

    private func monthGroups(_ ids: [String]) -> [(title: String, ids: [String])] {
        var order: [String] = [], groups: [String: [String]] = [:]
        for id in ids {
            let title = model.item(id)?.created.map { Format.month.string(from: $0) } ?? "No date"
            if groups[title] == nil { order.append(title) }
            groups[title, default: []].append(id)
        }
        return order.map { ($0, groups[$0]!) }
    }
}

// MARK: - Receipts & documents

struct UtilityView: View {
    @Environment(AppModel.self) private var model
    @State private var sort: PhotoSort = .newest

    var body: some View {
        let ids = model.sorted(model.utility, by: sort)
        let unmarked = ids.filter { !model.isMarked($0) }
        Page {
            PageHeader(title: "Receipts & Documents", symbol: "doc.text.viewfinder", color: .brown,
                       subtitle: "Photos Apple's on-device model considers \"utility\" shots: receipts, documents, whiteboards, labels, parking spots. Often useful for a day, then clutter. Some may still matter, so review them.")
            ActionBar {
                StatLabel(count: ids.count, unit: ids.count == 1 ? "photo" : "photos", bytes: model.bytes(of: ids))
            } trailing: {
                Picker("Sort", selection: $sort) { ForEach(PhotoSort.allCases) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().fixedSize()
                Button("Unmark All") { model.setMarked(ids, false) }
                    .disabled(unmarked.count == ids.count)
                Button { model.markAll(ids) } label: { Label("Mark All (\(unmarked.count.formatted()))", systemImage: "checkmark.circle") }
                    .disabled(unmarked.isEmpty)
            }
            if ids.isEmpty {
                EmptyState(phase: model.phase, analyzed: model.analyzedCount, message: "No receipts or documents found.")
            } else {
                PagedGrid(ids: ids).id(sort)
            }
        }
        .navigationTitle("Receipts & Documents")
    }
}

// MARK: - Marked for deletion

struct MarkedView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false
    @State private var confirmAlbum = false
    @State private var sort: PhotoSort = .newest

    var body: some View {
        let ids = model.sorted(Array(model.marked), by: sort)
        Page {
            PageHeader(title: "Marked for Deletion", symbol: "trash.fill", color: .red,
                       subtitle: "Everything you've marked, from every section. Click a photo to unmark it. When you're happy, delete them all at once. They go to Recently Deleted in Photos for 30 days.")
            if ids.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("Nothing marked yet").font(.title3.bold())
                    Text("Click photos in any section to mark them.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 60)
            } else {
                ActionBar {
                    StatLabel(count: ids.count, unit: ids.count == 1 ? "photo" : "photos", bytes: model.markedBytes)
                } trailing: {
                    if model.isWorking { ProgressView().controlSize(.small) }
                    Picker("Sort", selection: $sort) { ForEach(PhotoSort.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().fixedSize()
                    Button("Unmark All") { model.clearMarks() }
                    Button { confirmAlbum = true } label: { Label("Add to Album…", systemImage: "rectangle.stack.badge.plus") }
                        .help("Put them in an album in Photos, so you can look them over and delete them there")
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete \(ids.count.formatted())…", systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                }
                .disabled(model.isWorking)
                PagedGrid(ids: ids).id(sort)
            }
        }
        .navigationTitle("Marked for Deletion")
        .deleteConfirmation(isPresented: $confirmDelete)
        .confirmationDialog("Add \(model.describe(ids)) to an album?", isPresented: $confirmAlbum, titleVisibility: .visible) {
            Button("Add to “\(AppModel.reviewAlbumName)”") { Task { await model.addMarkedToAlbum() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Nothing is deleted. In Photos, open the album, select all (⌘A) and press ⌘⌫ to delete them there.")
        }
    }
}
