import SwiftUI
import SiftCore

/// Where you are in Quick Sift. Lives as long as the app, so switching tabs doesn't lose your place.
@MainActor
@Observable
final class QuickSiftSession {
    /// Groups you kept or skipped since opening the app.
    private(set) var handled: Set<String> = []
    private(set) var skipped: Set<String> = []
    /// The groups still to go, kept up to date by `QueueWatcher`.
    fileprivate(set) var open: [String] = []
    private var history: [(id: String, choice: GroupChoice?)] = []
    var canUndo: Bool { !history.isEmpty }

    func queue(_ model: AppModel) -> [PhotoCluster] { model.openGroups.filter { !handled.contains($0.id) } }

    func keep(_ ids: [String], in cluster: PhotoCluster, model: AppModel) {
        history.append((cluster.id, model.settle(cluster, keeping: ids)))
        handled.insert(cluster.id)
    }

    func skip(_ cluster: PhotoCluster) {
        history.append((cluster.id, nil))
        handled.insert(cluster.id); skipped.insert(cluster.id)
    }

    /// Returns the group that is open again.
    func undo(model: AppModel) -> String? {
        guard let last = history.popLast() else { return nil }
        if let choice = last.choice { model.undo(choice) }
        handled.remove(last.id); skipped.remove(last.id)
        return last.id
    }

    /// Forgets steps whose group is gone, because its photos were deleted or it was hidden.
    func prune(_ model: AppModel) {
        let known = Set((model.duplicates + model.videoDuplicates + model.similar).map(\.id))
        if history.contains(where: { !known.contains($0.id) }) { history.removeAll { !known.contains($0.id) } }
        if !skipped.isSubset(of: known) { skipped.formIntersection(known) }
    }

    func revisitSkipped() {
        handled.subtract(skipped)
        history.removeAll { skipped.contains($0.id) && $0.choice == nil }
        skipped = []
    }
}

/// One group at a time: keep the best, pick another, or skip. Only marks photos; deleting stays on the Marked page.
struct QuickSiftScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(QuickSiftSession.self) private var session
    @Environment(ViewerState.self) private var viewer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize

    /// The group on screen. Stays put while its photos animate away.
    @State private var current: PhotoCluster?
    /// The photos in the order shown, the big one first.
    @State private var order: [String] = []
    @State private var keep: Set<String> = []
    @State private var changed = false
    @State private var leaving = Leaving.no
    @State private var drag: CGFloat = 0
    @State private var keptCount = 0

    private enum Leaving { case no, kept, skipped }

    var body: some View {
        TimelineView(.everyMinute) { time in
            let palette = SkyPalette(SkyPhase.shown(at: time.date))
            ZStack {
                palette.ground.ignoresSafeArea()
                if let current {
                    group(current)
                } else if model.phase == .loading || model.phase == .grouping {
                    ProgressView(model.phase == .loading ? "Reading your library…" : "Finding duplicates…").controlSize(.large)
                } else {
                    finished
                }
            }
            .environment(\.colorScheme, .dark)
            .toolbarColorScheme(.dark, for: .navigationBar, .tabBar)
            .toolbarBackground(palette.ground, for: .navigationBar)
            .toolbarBackgroundVisibility(textSize.isAccessibilitySize ? .visible : .automatic, for: .navigationBar)
            .navigationSubtitle(current == nil ? "" : "\((session.handled.count + 1).formatted()) of \((session.handled.count + max(session.open.count, 1)).formatted())")
            .onChange(of: session.open, initial: true) { if leaving == .no { sync() } }
        }
        .background(QueueWatcher())
        .navigationTitle("Quick Sift")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
                    .tint(.white)
                    .disabled(!session.canUndo || leaving != .no)
            }
        }
        .onAppear {
            guard leaving == .no else { return }
            // Start over on this group unless you were in the middle of choosing.
            if !changed || current.map({ Set(order) != Set(model.undecided(in: $0)) }) ?? true { current = nil }
            sync()
        }
        .sensoryFeedback(.success, trigger: keptCount)
    }

    // MARK: One group

    @ViewBuilder
    private func group(_ cluster: PhotoCluster) -> some View {
        let big = order.first ?? cluster.memberIDs[0]
        Group {
            if textSize.isAccessibilitySize {
                ScrollView {
                    content(cluster, big)
                    note(cluster).padding(20)
                }
            } else {
                content(cluster, big)
            }
        }
        .safeAreaInset(edge: .bottom) { buttons(cluster) }
        .id(cluster.id)
        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .offset(x: 44).combined(with: .opacity), removal: .opacity))
    }

    private func content(_ cluster: PhotoCluster, _ big: String) -> some View {
        VStack(spacing: 18) {
            // The photo takes the room it needs first, so everything about it sits right under it.
            VStack(spacing: 10) {
                mainPhoto(cluster, big)
                details(big)
                WrapLayout(spacing: 6, centered: true) {
                    ForEach(model.pickFacts(big, in: cluster), id: \.text) { PickTag(fact: $0) }
                }
                .opacity(leaving == .no ? 1 : 0)
            }
            .layoutPriority(1)
            others(cluster)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    /// Date and time, then resolution, file type and size.
    private func details(_ id: String) -> some View {
        VStack(spacing: 2) {
            if let date = model.item(id)?.created {
                Text(date.formatted(date: .abbreviated, time: .shortened)).font(.subheadline.weight(.semibold))
            }
            Text(specs(id)).font(.footnote).foregroundStyle(.white.opacity(0.75))
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)   // part of the photo's own label
    }

    private func mainPhoto(_ cluster: PhotoCluster, _ big: String) -> some View {
        QuickPhoto(id: big, label: changed ? "Your Pick" : "Best")
            .id(big)
            .transition(.opacity)
            .contextMenu { menu(big, cluster) } preview: { PreviewImage(id: big).environment(model) }
            .onTapGesture { viewer.open(big, in: order) }
            .accessibilityLabel("The one to keep. \(detail(big))")
            .accessibilityHint("Opens full screen")
            .frame(maxWidth: .infinity, maxHeight: textSize.isAccessibilitySize ? 340 : nil)
            .scaleEffect(leaving == .kept && !reduceMotion ? 1.03 : 1)
            .offset(x: leaving == .skipped && !reduceMotion ? -60 : drag)
            .rotationEffect(.degrees(Double(drag) / 40))
            .opacity(leaving == .skipped ? 0 : 1)
            .gesture(swipe(cluster))
    }

    private func others(_ cluster: PhotoCluster) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(Array(order.dropFirst().enumerated()), id: \.element) { i, id in
                    let stays = keep.contains(id)
                    VStack(spacing: 4) {
                        QuickThumb(id: id, keep: stays)
                            .contextMenu { menu(id, cluster) } preview: { PreviewImage(id: id).environment(model) }
                            .onTapGesture { choose(id) }
                            .accessibilityElement()
                            .accessibilityLabel("Photo \(i + 2) of \(order.count)\(stays ? ", also kept" : ""). \(detail(id))")
                            .accessibilityHint("Keeps this one instead")
                            .accessibilityAddTraits(.isButton)
                        Text(drawback(id, cluster) ?? " ")
                            .font(.caption2).foregroundStyle(.white.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.7)
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .frame(maxWidth: 83)
                    }
                    // The ones you don't keep drop away.
                    .offset(y: leaving == .kept && !stays && !reduceMotion ? 120 : 0)
                    .rotationEffect(.degrees(leaving == .kept && !stays && !reduceMotion ? (i.isMultiple(of: 2) ? -10 : 10) : 0))
                    .opacity(leaving == .skipped || leaving == .kept && !stays ? 0 : 1)
                }
            }
            .padding(.vertical, 3)
            .frame(minWidth: 0, maxWidth: .infinity)
            .containerRelativeFrame(.horizontal, alignment: .center) { width, _ in max(width, CGFloat(order.count - 1) * 93 - 10) }
        }
        .scrollClipDisabled()
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func buttons(_ cluster: PhotoCluster) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button { skip(cluster) } label: {
                    Text("Skip").font(.headline).foregroundStyle(.white).frame(maxWidth: 90)
                }
                .buttonStyle(.glass).controlSize(.large)
                Button { settle(cluster) } label: {
                    Text(keep.count == 1 ? "Keep This One" : keep.count == order.count ? "Keep All \(keep.count)" : "Keep These \(keep.count)")
                        .font(.headline).foregroundStyle(Color(rgb: 0x2B1408)).frame(maxWidth: .infinity)
                }
                .modifier(MainButton(topPadding: 0))
            }
            .disabled(leaving != .no)
            if !textSize.isAccessibilitySize { note(cluster) }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 20)
        .padding(.top, 10).padding(.bottom, 10)
        // Very large text scrolls, so it needs something to disappear behind.
        .background { if textSize.isAccessibilitySize { SkyPalette(SkyPhase.shown(at: .now)).ground.ignoresSafeArea() } }
    }

    private func note(_ cluster: PhotoCluster) -> some View {
        let marks = model.toMark(in: cluster, keeping: keep).filter(order.contains).count
        return Text(marks == 0 ? "Nothing gets marked." : "Marks the other \(marks == 1 ? "one" : marks.formatted()). Nothing is deleted until you confirm.")
            .font(.caption).foregroundStyle(.white.opacity(0.75))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func menu(_ id: String, _ cluster: PhotoCluster) -> some View {
        if id != order.first {
            Button("Keep This One Instead", systemImage: "star") { choose(id) }
        }
        if !keep.contains(id) {
            Button("Keep This One Too", systemImage: "star.circle") { withAnimation(.snappy) { _ = keep.insert(id); changed = true } }
        } else if keep.count > 1 && id != order.first {
            Button("Don't Keep This One", systemImage: "star.slash") { withAnimation(.snappy) { _ = keep.remove(id); changed = true } }
        }
        Button("View Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { viewer.open(id, in: order) }
        Button(cluster.kind == .duplicate ? "Not Duplicates – Hide Group" : "Not Similar – Hide Group", systemImage: "eye.slash") {
            model.dismissCluster(cluster)
        }
    }

    /// What counts against a photo, most telling first: "Smaller" says more than "JPEG".
    private func drawback(_ id: String, _ cluster: PhotoCluster) -> String? {
        let against = model.facts(id, in: cluster).filter { !$0.good }
        return (against.first { $0.text == "Smaller" } ?? against.first { $0.symbol != nil } ?? against.first)?.text
    }

    /// "4032×3024 · HEIC · 2.7 MB"
    private func specs(_ id: String) -> String {
        guard let item = model.item(id) else { return "" }
        let record = model.record(id), type = Format.fileType(record?.uti ?? "")
        return SectionInfo.join("\(item.width)×\(item.height)", type.isEmpty ? nil : type, SectionInfo.size(record?.fileSize ?? 0))
    }

    private func detail(_ id: String) -> String {
        SectionInfo.join(model.item(id)?.created?.formatted(date: .abbreviated, time: .shortened), specs(id))
    }

    // MARK: Finished

    @ViewBuilder private var finished: some View {
        VStack(spacing: 8) {
            if model.analyzedCount == 0 {
                Text("Scan first").font(.largeTitle.bold())
                Text("Quick Sift goes through your duplicates and similar shots one group at a time. Scan your library to find them.")
                Button { viewer.tab = .cleanUp } label: { label("Go to Clean Up") }.modifier(MainButton())
            } else if model.marked.isEmpty {
                Text("All caught up").font(.largeTitle.bold())
                Text(session.skipped.isEmpty ? "There are no groups left to go through." : "You skipped \(SectionInfo.plural(session.skipped.count, "group")).")
            } else {
                Text(Format.bytes(model.markedBytes)).font(.system(size: 44, weight: .bold)).minimumScaleFactor(0.6).lineLimit(1)
                Text("ready to clear. Nothing is deleted until you confirm.")
                Button { viewer.tab = .marked } label: { label("Review \(model.describe(Array(model.marked)).capitalized)") }.modifier(MainButton())
            }
            if !session.skipped.isEmpty {
                Button { session.revisitSkipped() } label: {
                    Text("Go Through Skipped Again").font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass).controlSize(.large).padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 460)
        .padding(.horizontal, 28)
        .transition(.opacity)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.headline).foregroundStyle(Color(rgb: 0x2B1408)).frame(maxWidth: .infinity)
    }

    // MARK: Actions

    /// Shows the first open group, unless the one on screen is still open.
    private func sync(showing id: String? = nil) {
        if model.phase == .idle { session.prune(model) }
        let queue = session.queue(model)
        if id == nil, let current, queue.contains(current) { return }
        let next = queue.first { $0.id == id } ?? queue.first
        current = next
        // Photos already marked elsewhere are decided, so they stay out of it.
        let best = next.map(model.suggestion) ?? []
        order = best + (next.map(model.arranged) ?? []).filter { !best.contains($0) && !model.marked.contains($0) }
        keep = Set(best)
        changed = next.map { model.isKeeperOverridden($0) && !keep.isDisjoint(with: model.keepers(in: $0)) } ?? false
    }

    /// Puts another photo in the big spot. It takes over from the one that was there.
    private func choose(_ id: String) {
        guard leaving == .no, let i = order.firstIndex(of: id), i > 0 else { return }
        withAnimation(reduceMotion ? nil : .snappy) {
            if !keep.contains(id) { keep.remove(order[0]); keep.insert(id); changed = true }
            order.swapAt(0, i)
        }
    }

    private func settle(_ cluster: PhotoCluster) {
        guard leaving == .no else { return }
        leave(.kept, for: 0.42) { session.keep(order.filter(keep.contains), in: cluster, model: model) }
        keptCount += 1
    }

    private func skip(_ cluster: PhotoCluster) {
        guard leaving == .no else { return }
        leave(.skipped, for: 0.2) { session.skip(cluster) }
    }

    /// Records the choice at once, then lets the photos animate away before the next group comes in.
    private func leave(_ how: Leaving, for seconds: Double, record: () -> Void) {
        withAnimation(.easeIn(duration: seconds * 0.8)) { leaving = how; drag = 0 }
        record()
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            withAnimation(.easeOut(duration: 0.28)) { changed = false; sync(); leaving = .no }
        }
    }

    private func undo() {
        withAnimation(.easeOut(duration: 0.28)) { sync(showing: session.undo(model: model)) }
    }

    /// Right keeps, left skips.
    private func swipe(_ cluster: PhotoCluster) -> some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { v in
                guard leaving == .no, abs(v.translation.width) > abs(v.translation.height) else { return }
                drag = v.translation.width
            }
            .onEnded { v in
                guard leaving == .no else { return }
                if drag > 100 { settle(cluster) } else if drag < -100 { skip(cluster) } else { withAnimation(.snappy) { drag = 0 } }
            }
    }
}

/// Finds the groups still to go. On its own so that dragging a photo doesn't look through a big library on every frame.
private struct QueueWatcher: View {
    @Environment(AppModel.self) private var model
    @Environment(QuickSiftSession.self) private var session

    var body: some View {
        Color.clear.onChange(of: session.queue(model).map(\.id), initial: true) { _, now in session.open = now }
    }
}

/// What speaks for the big photo. Green sets it apart from the others, amber is a reason to pick another,
/// and plain is just as true of the rest.
private struct PickTag: View {
    let fact: CopyFact

    var body: some View {
        HStack(spacing: 4) {
            if let symbol = fact.symbol { Image(systemName: symbol).imageScale(.small) }
            Text(fact.text)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .foregroundStyle(fact.setsApart && !fact.good ? Color(rgb: 0x2B1408) : .white)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(!fact.setsApart ? .white.opacity(0.16) : fact.good ? Color(rgb: 0x1B8A3C) : .siftAmber, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityHint(fact.help)
    }
}

/// The big photo, shown whole, outlined in green.
private struct QuickPhoto: View {
    @Environment(AppModel.self) private var model
    let id: String
    let label: String
    @State private var image: UIImage?

    var body: some View {
        let item = model.item(id)
        let ratio = CGFloat(max(item?.width ?? 4, 1)) / CGFloat(max(item?.height ?? 3, 1))
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Color.white.opacity(0.08)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .aspectRatio(min(max(ratio, 0.45), 2.4), contentMode: .fit)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.green, lineWidth: 4) }
            .overlay(alignment: .topLeading) {
                Label(label, systemImage: "star.fill")
                    .font(.footnote.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color(rgb: 0x1B8A3C), in: Capsule())
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .padding(12)
            }
            .overlay(alignment: .bottomLeading) { MediaBadge(item: item).padding(12) }
            .contentShape(shape)
            .contentShape(.contextMenuPreview, shape)
            .task {
                guard let asset = model.asset(id) else { return }
                for await img in PhotoLibrary.shared.largeImages(for: asset, side: 1400) { image = img }
            }
    }
}

private struct QuickThumb: View {
    @Environment(AppModel.self) private var model
    let id: String
    let keep: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        PhoneThumb(asset: model.asset(id), points: 83)
            .frame(width: 83, height: 83)
            .clipShape(shape)
            .overlay { if keep { shape.strokeBorder(.green, lineWidth: 3) } }
            .overlay(alignment: .bottomLeading) { MediaBadge(item: model.item(id)).padding(5) }
            .contentShape(shape)
            .contentShape(.contextMenuPreview, shape)
    }
}

/// Video length or the Live Photo symbol.
private struct MediaBadge: View {
    let item: PhotoItem?

    var body: some View {
        if let item, item.isVideo || item.isLivePhoto {
            Label(item.isVideo ? Format.clock(item.duration) : "Live", systemImage: item.isVideo ? "play.fill" : "livephoto")
                .labelStyle(.titleAndIcon)
                .font(.caption2.bold()).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(0.6), in: Capsule())
        }
    }
}
