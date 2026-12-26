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
    @Environment(\.skyPhase) private var phase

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
        ZStack {
            SkyStage(phase: phase).animation(.easeInOut(duration: 0.8), value: phase)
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
        .toolbarBackground(SkyAccents(phase).stage, for: .navigationBar)
        .toolbarBackgroundVisibility(textSize.isAccessibilitySize ? .visible : .automatic, for: .navigationBar)
        .onChange(of: session.open, initial: true) { if leaving == .no { sync() } }
        .background(QueueWatcher())
        .navigationTitle("Quick Sift")
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            // On the same line as the title and the button.
            if current != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    let done = session.handled.count
                    Text("\((done + 1).formatted()) of \((done + max(session.open.count, 1)).formatted())")
                        .font(.subheadline).monospacedDigit().foregroundStyle(.white.opacity(0.85))
                        .fixedSize()
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
                .sharedBackgroundVisibility(.hidden)
            }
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
                    note(cluster).padding(pageMargin)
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
            // Large enough to read easily, small enough that a date stays on one line.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .layoutPriority(1)
            others(cluster)
        }
        .padding(.horizontal, pageMargin)
        .padding(.top, 8)
    }

    /// Date and time, then resolution, file type and size.
    private func details(_ id: String) -> some View {
        VStack(spacing: 2) {
            if let date = model.item(id)?.created {
                Text(date.formatted(date: .abbreviated, time: .shortened)).font(.subheadline.weight(.semibold))
            }
            Text(model.specs(id)).font(.footnote).foregroundStyle(.white.opacity(0.75))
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
            .overlay(alignment: .bottomTrailing) {
                // Leaves room for a video's length in the other corner.
                if order.count > 1 {
                    compareButton(cluster)
                        .padding(.leading, model.item(big)?.isVideo == true ? 78 : 12).padding([.trailing, .bottom], 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: textSize.isAccessibilitySize ? 340 : nil)
            .scaleEffect(leaving == .kept && !reduceMotion ? 1.03 : 1)
            .offset(x: leaving == .skipped && !reduceMotion ? -60 : drag)
            .rotationEffect(.degrees(Double(drag) / 40))
            .opacity(leaving == .skipped ? 0 : 1)
            .gesture(swipe(cluster))
    }

    private func compareButton(_ cluster: PhotoCluster) -> some View {
        Button { compare(nil, cluster) } label: {
            ViewThatFits(in: .horizontal) {
                Label("Compare", systemImage: "square.split.2x1").labelStyle(.titleAndIcon).fixedSize()
                Image(systemName: "square.split.2x1")
            }
            .font(.footnote.bold()).foregroundStyle(.white)
        }
        .buttonStyle(.glass).controlSize(.small)
        .accessibilityLabel("Compare")
        .accessibilityHint("Shows two of them on top of each other")
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .opacity(leaving == .no ? 1 : 0)
    }

    private func compare(_ id: String?, _ cluster: PhotoCluster) {
        viewer.compare = CompareSession(cluster, ids: order, with: id, kept: keep) { choose($0) }
    }

    /// The rest of the group, as big as the room under the big photo allows, but always smaller than the big one.
    private func others(_ cluster: PhotoCluster) -> some View {
        let rest = Array(order.dropFirst())
        let notes = rest.map { notes($0, cluster) }
        let main = order.first.flatMap(model.item).map(QuickPhoto.ratio) ?? 1
        return GeometryReader { geo in
            let plan = ThumbPlan(count: rest.count, area: geo.size, notes: notes.map(\.count).max() ?? 0,
                                 aspect: rest.first.flatMap(model.item).map(QuickPhoto.ratio) ?? 1,
                                 main: CGSize(width: geo.size.width, height: min(geo.size.width / main, textSize.isAccessibilitySize ? 340 : .infinity)))
            let tiles = ForEach(Array(rest.enumerated()), id: \.element) { i, id in
                other(id, i, plan: plan, notes: notes[i], in: cluster)
            }
            if plan.scrolls {
                ScrollView(.horizontal, showsIndicators: false) { HStack(alignment: .top, spacing: ThumbPlan.gap) { tiles } }
                    .scrollClipDisabled()
            } else {
                WrapLayout(spacing: ThumbPlan.gap, centered: true) { tiles }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(minHeight: 124, maxHeight: textSize.isAccessibilitySize ? 200 : .infinity)
        .frame(height: textSize.isAccessibilitySize ? 200 : nil)
    }

    private func other(_ id: String, _ i: Int, plan: ThumbPlan, notes: [CopyFact], in cluster: PhotoCluster) -> some View {
        let stays = keep.contains(id)
        return VStack(spacing: ThumbPlan.noteGap) {
            QuickThumb(id: id, keep: stays, size: plan.size)
                .contextMenu { menu(id, cluster) } preview: { PreviewImage(id: id).environment(model) }
                .onTapGesture { choose(id) }
                .accessibilityElement()
                .accessibilityLabel("Photo \(i + 2) of \(order.count)\(stays ? ", also kept" : ""). \(detail(id))")
                .accessibilityHint("Keeps this one instead")
                .accessibilityAddTraits(.isButton)
            if plan.noteRows > 0 {
                OtherTags(facts: notes, shared: Set(order.first.map { model.facts($0, in: cluster).map(\.text) } ?? []))
                    .frame(width: plan.noteWidth, height: ThumbPlan.height(ofNotes: plan.noteRows), alignment: .top)
            }
        }
        // The ones you don't keep drop away.
        .offset(y: leaving == .kept && !stays && !reduceMotion ? 120 : 0)
        .rotationEffect(.degrees(leaving == .kept && !stays && !reduceMotion ? (i.isMultiple(of: 2) ? -10 : 10) : 0))
        .opacity(leaving == .skipped || leaving == .kept && !stays ? 0 : 1)
    }

    private func buttons(_ cluster: PhotoCluster) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button { skip(cluster) } label: {
                    Text("Skip").font(.headline).foregroundStyle(.white).frame(maxWidth: 90)
                }
                .buttonStyle(.glass).controlSize(.large)
                Button { settle(cluster) } label: {
                    Text(textSize.isAccessibilitySize ? (keep.count == 1 ? "Keep" : "Keep \(keep.count)") : keep.count == 1 ? "Keep This One" : keep.count == order.count ? "Keep All \(keep.count)" : "Keep These \(keep.count)")
                        .font(.headline).foregroundStyle(Color(rgb: 0x2B1408)).frame(maxWidth: .infinity)
                }
                .modifier(MainButton(topPadding: 0))
            }
            .disabled(leaving != .no)
            if !textSize.isAccessibilitySize { note(cluster) }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, pageMargin)
        .padding(.top, 10).padding(.bottom, 10)
        // Very large text scrolls, so it needs something to disappear behind.
        .background { if textSize.isAccessibilitySize { SkyAccents(phase).stageHill.ignoresSafeArea() } }
    }

    private func note(_ cluster: PhotoCluster) -> some View {
        let marks = model.toMark(in: cluster, keeping: keep).filter(order.contains).count
        return Text(marks == 0 ? "Nothing gets marked." : "Marks \(marks.formatted()) \(marks == 1 ? "other" : "others"). Nothing is deleted until you confirm.")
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
        if order.count > 1 {
            Button("Compare", systemImage: "square.split.2x1") { compare(id, cluster) }
        }
        Button("View Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { viewer.open(id, in: order) }
        Button(cluster.kind == .duplicate ? "Not Duplicates – Hide Group" : "Not Similar – Hide Group", systemImage: "eye.slash") {
            model.dismissCluster(cluster)
        }
    }

    /// How a photo compares, most telling first, in case there's only room for one: "Smaller" says more than "JPEG".
    private func notes(_ id: String, _ cluster: PhotoCluster) -> [CopyFact] {
        func rank(_ f: CopyFact) -> Int { f.good ? 3 : f.text == "Smaller" ? 0 : f.symbol != nil ? 1 : 2 }
        return model.facts(id, in: cluster).enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    private func detail(_ id: String) -> String {
        SectionInfo.join(model.item(id)?.created?.formatted(date: .abbreviated, time: .shortened), model.specs(id))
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
        .padding(.horizontal, pageMargin)
        // The middle of the whole screen, not of the space between the bars.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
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
        .background(!fact.setsApart ? .white.opacity(0.16) : fact.good ? Color(rgb: 0x187C35) : Color(rgb: 0xFFB648), in: Capsule())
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

    /// Width divided by height, within reason.
    static func ratio(_ item: PhotoItem) -> CGFloat { min(max(CGFloat(max(item.width, 1)) / CGFloat(max(item.height, 1)), 0.45), 2.4) }

    var body: some View {
        let item = model.item(id)
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Color.white.opacity(0.08)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .aspectRatio(item.map(Self.ratio) ?? 4 / 3, contentMode: .fit)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.green, lineWidth: 4) }
            .overlay(alignment: .topLeading) {
                Label(label, systemImage: "star.fill")
                    .font(.footnote.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color(rgb: 0x187C35), in: Capsule())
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

/// The ovals under one of the other photos. Leaves out the least telling ones when they don't all fit.
private struct OtherTags: View {
    let facts: [CopyFact]
    /// Just as true of the big photo, so it isn't a reason to prefer this one.
    let shared: Set<String>

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach((0..<facts.count).reversed(), id: \.self) { last in
                PackedRows(centered: true) {
                    ForEach(facts.prefix(last + 1), id: \.text) { fact in
                        Text(fact.text)
                            .font(.caption2.weight(.semibold)).foregroundStyle(.white)
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .padding(.horizontal, 7)
                            .frame(height: ThumbPlan.noteHeight)
                            .background(fact.good && !shared.contains(fact.text) ? Color(rgb: 0x187C35) : .white.opacity(0.16), in: Capsule())
                            .accessibilityHint(fact.help)
                    }
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

/// How big the other photos can be in the space they have: one or two rows, or a row to scroll when there are many.
private struct ThumbPlan {
    static let gap: CGFloat = 10, noteHeight: CGFloat = 20, noteGap: CGFloat = 7
    let size: CGSize
    let scrolls: Bool
    /// Lines of ovals under each photo, and how wide they may be.
    let noteRows: Int
    let noteWidth: CGFloat

    static func height(ofNotes rows: Int) -> CGFloat { CGFloat(rows) * noteHeight + CGFloat(max(0, rows - 1)) * 4 }

    /// `main`: the size of the big photo, which the others stay well under.
    init(count: Int, area: CGSize, notes: Int, aspect: CGFloat, main: CGSize) {
        let gap = Self.gap, smallest: CGFloat = 76, most = CGSize(width: main.width * 0.8, height: main.height * 0.8)
        // Two lines of ovals when there are only one or two photos and enough height, otherwise one.
        let lines = notes == 0 ? 0 : notes > 2 && count <= 2 && area.height >= 170 ? 2 : 1
        let label = lines == 0 ? 0 : Self.height(ofNotes: lines) + Self.noteGap
        noteRows = lines
        func room(_ rows: CGFloat) -> CGFloat { min(most.height, (area.height - gap * (rows - 1)) / rows - label) }
        if count <= 1 {
            // On its own it shows whole, unless that would make it a sliver.
            let shape = max(aspect, 0.62), height = max(smallest, min(room(1), most.width / shape))
            size = CGSize(width: (height * shape).rounded(.down), height: height.rounded(.down)); scrolls = false
            noteWidth = area.width
            return
        }
        let shape = min(max(aspect, 0.7), 1.6)
        let rows: CGFloat = count >= 4 && room(2) >= smallest ? 2 : 1
        let columns = CGFloat(count <= 3 ? count : Int((CGFloat(count) / rows).rounded(.up)))
        let width = ((area.width - gap * (columns - 1)) / columns).rounded(.down)
        let height = max(smallest, room(rows))
        guard width >= smallest else {
            let side = min(max(smallest, room(1)), 150).rounded(.down)
            size = CGSize(width: side, height: side); scrolls = true
            noteWidth = side
            return
        }
        // Close to the photos' own shape, so not much is cut off.
        // Small ones may be a bit taller, to use the room below them.
        let fitted = min(height, width * max(1 / min(shape, 1), count >= 4 ? 1.35 : 1))
        size = CGSize(width: min(width, max(smallest, fitted * max(shape, 1) * 1.25)).rounded(.down), height: fitted.rounded(.down)); scrolls = false
        noteWidth = size.width
    }
}

private struct QuickThumb: View {
    @Environment(AppModel.self) private var model
    let id: String
    let keep: Bool
    let size: CGSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        PhoneThumb(asset: model.asset(id), points: max(size.width, size.height), aspect: size.width / size.height)
            .frame(width: size.width, height: size.height)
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
            let text = item.isVideo ? Format.clock(item.duration) : "Live", symbol = item.isVideo ? "play.fill" : "livephoto"
            // Always on one line. On a very narrow photo the length stays and the symbol goes.
            ViewThatFits(in: .horizontal) {
                oval { Label(text, systemImage: symbol).labelStyle(.titleAndIcon) }
                oval { if item.isVideo { Text(text) } else { Image(systemName: symbol) } }
            }
        }
    }

    private func oval(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(.caption2.bold().monospacedDigit()).foregroundStyle(.white)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.black.opacity(0.6), in: Capsule())
    }
}
