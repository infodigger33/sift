import SwiftUI
import SiftCore

/// One group at a time: keep the best, pick another, or skip. Only marks photos; deleting stays on the Marked page.
struct QuickSiftView: View {
    @Environment(AppModel.self) private var model
    @Environment(QuickSiftSession.self) private var session
    @Environment(PreviewController.self) private var preview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skyPhase) private var phase

    @State private var hand = QuickSiftHand()
    @State private var leaving = Leaving.no

    private enum Leaving { case no, kept, skipped }

    var body: some View {
        ZStack {
            SkyStage(phase: phase, edges: .vertical).animation(.easeInOut(duration: 0.8), value: phase)
            if let cluster = hand.current {
                VStack(spacing: Layout.sectionSpacing) {
                    header
                    group(cluster)
                    buttons(cluster)
                }
                .padding(Layout.pagePadding)
            } else if model.phase == .loading || model.phase == .grouping {
                ProgressView(model.phase == .loading ? "Reading your library…" : "Finding duplicates…")
            } else {
                finished.ignoresSafeArea(edges: .vertical)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background { QueueWatcher() }
        .onChange(of: session.open, initial: true) { if leaving == .no { deal() } }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle("Quick Sift")
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Quick Sift").font(.largeTitle.bold())
            Spacer()
            let done = session.handled.count
            Text("\((done + 1).formatted()) of \((done + max(session.open.count, 1)).formatted())")
                .monospacedDigit().foregroundStyle(.white.opacity(0.85))
            undoButton
        }
    }

    private var undoButton: some View {
        let ready = session.canUndo && leaving == .no
        return Button(action: undo) { Label("Undo", systemImage: "arrow.uturn.backward").foregroundStyle(.white.opacity(ready ? 1 : 0.45)).padding(.horizontal, 4) }
            .buttonStyle(.glass).controlSize(.large)
            .keyboardShortcut("z")
            .disabled(!ready)
            .help("Go back one group (⌘Z)")
    }

    // MARK: One group

    private func group(_ cluster: PhotoCluster) -> some View {
        let rest = Array(hand.order.dropFirst()), notes = rest.map { model.notes($0, in: cluster) }
        return GeometryReader { geo in
            if let big = hand.order.first {
                let plan = StagePlan(area: geo.size, main: ratio(big), others: rest.map(ratio), hasNotes: notes.contains { !$0.isEmpty })
                HStack(alignment: .top, spacing: plan.space) {
                    main(big, cluster, plan)
                    if !rest.isEmpty { others(rest, notes, cluster, plan) }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .id(cluster.id)
        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .offset(x: 44).combined(with: .opacity), removal: .opacity))
    }

    private func main(_ big: String, _ cluster: PhotoCluster, _ plan: StagePlan) -> some View {
        VStack(spacing: 10) {
            StagePhoto(id: big, size: plan.main, label: hand.changed ? "Your Pick" : "Best")
                .modifier(HoldToPeek(id: big, label: "The one to keep. \(model.dateAndSpecs(big))") { preview.open(big, in: hand.order) })
                .contextMenu { menu(big, cluster) }
                .overlay(alignment: .bottomTrailing) {
                    if hand.order.count > 1 {
                        Button { compare(nil, cluster) } label: {
                            Group {
                                // Just the symbol on a narrow photo, so it never runs into a video's length.
                                if plan.main.width < 190 { Image(systemName: "square.split.2x1").accessibilityLabel("Compare") }
                                else { Label("Compare", systemImage: "square.split.2x1") }
                            }
                            .font(.callout.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 11).frame(height: 28)
                            // As dark as the other labels on photos, so it reads on any picture.
                            .background(.black.opacity(0.6), in: Capsule())
                            .contentShape(Capsule())
                        }
                            .buttonStyle(.plain)
                            .keyboardShortcut("c", modifiers: [])
                            .help("See two of them on top of each other (C)")
                            .padding(12)
                    }
                }
                .id(big)
                .transition(.opacity)
                .scaleEffect(leaving == .kept && !reduceMotion ? 1.02 : 1)
            VStack(spacing: 2) {
                if let date = model.item(big)?.created {
                    Text(date.formatted(date: .abbreviated, time: .shortened)).font(.title3.weight(.semibold))
                }
                Text(model.specs(big)).foregroundStyle(.white.opacity(0.75))
            }
            .lineLimit(1)
            PackedRows(spacing: 6, centered: true) {
                ForEach(model.pickFacts(big, in: cluster), id: \.text) { PickTag(fact: $0, font: .callout).help($0.help) }
            }
            .frame(height: StagePlan.tags, alignment: .top)
        }
        .frame(width: plan.pane)
        .offset(x: leaving == .skipped && !reduceMotion ? -60 : 0)
        .opacity(leaving == .skipped ? 0 : 1)
    }

    private func others(_ rest: [String], _ notes: [[CopyFact]], _ cluster: PhotoCluster, _ plan: StagePlan) -> some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(plan.tile), spacing: StagePlan.tileGap, alignment: .top), count: plan.columns),
                      spacing: StagePlan.tileGap) {
                ForEach(Array(rest.enumerated()), id: \.element) { i, id in
                    let stays = hand.keep.contains(id), drops = leaving == .kept && !stays
                    VStack(spacing: StagePlan.noteGap) {
                        SmallPhoto(id: id, size: plan.others[i], number: i + 1, keep: stays)
                            .modifier(HoldToPeek(id: id, label: "Photo \(i + 2) of \(hand.order.count)\(stays ? ", also kept" : ""). \(model.dateAndSpecs(id))") { choose(id) })
                            .contextMenu { menu(id, cluster) }
                            .help("Click to keep this one instead. Hold to see it larger.")
                        if plan.hasNotes {
                            SmallTags(facts: notes[i], shared: Set(hand.order.first.map { model.facts($0, in: cluster).map(\.text) } ?? []))
                                .frame(width: plan.tile, height: StagePlan.notes, alignment: .top)
                        }
                    }
                    // The ones you don't keep drop away.
                    .offset(y: drops && !reduceMotion ? 120 : 0)
                    .rotationEffect(.degrees(drops && !reduceMotion ? (i.isMultiple(of: 2) ? -8 : 8) : 0))
                    .opacity(leaving == .skipped || drops ? 0 : 1)
                }
            }
        }
        .scrollDisabled(!plan.scrolls)
        .scrollIndicators(plan.scrolls ? .automatic : .never)
        .scrollClipDisabled(!plan.scrolls)
        .frame(width: plan.side, height: plan.sideHeight)
    }

    private func buttons(_ cluster: PhotoCluster) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button { skip(cluster) } label: { Text("Skip").font(.headline).foregroundStyle(.white).frame(width: 90, height: 28) }
                    .buttonStyle(.glass).buttonBorderShape(.capsule)
                    .keyboardShortcut("s", modifiers: [])
                    .help("Leave this group for later (S)")
                Button { settle(cluster) } label: { Text(hand.keepTitle).font(.headline).frame(width: 190) }
                    .buttonStyle(HeroButton(color: SkyAccents(phase).button))
                    .keyboardShortcut(.defaultAction)
                    .help("Keep what's outlined in green and mark the rest (Return)")
            }
            .disabled(leaving != .no)
            VStack(spacing: 3) {
                Text(hand.note(model))
                Text(hand.order.count > 1 ? "Return keeps · S skips · \(numbers) swaps · C compares · Space enlarges" : "Return keeps · S skips · Space enlarges")
                    .foregroundStyle(.white.opacity(0.6))
            }
            .font(.callout).foregroundStyle(.white.opacity(0.85))
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .background { keys }
    }

    private var numbers: String { hand.order.count == 2 ? "1" : "1–\(min(hand.order.count - 1, 9))" }

    /// Keys without a button of their own.
    private var keys: some View {
        ZStack {
            ForEach(Array(hand.order.dropFirst().prefix(9).enumerated()), id: \.offset) { i, id in
                Button("Keep photo \(i + 1) instead") { choose(id) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
            }
            Button("Large Preview") {
                if let id = preview.hoveredID.flatMap({ hand.order.contains($0) ? $0 : nil }) ?? hand.order.first { preview.open(id, in: hand.order) }
            }
            .keyboardShortcut(.space, modifiers: [])
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private func menu(_ id: String, _ cluster: PhotoCluster) -> some View {
        if id != hand.order.first { Button("Keep This One Instead") { choose(id) } }
        if !hand.keep.contains(id) {
            Button("Keep This One Too") { withAnimation(.snappy) { hand.keepToo(id) } }
        } else if hand.keep.count > 1 && id != hand.order.first {
            Button("Don't Keep This One") { withAnimation(.snappy) { hand.dontKeep(id) } }
        }
        Divider()
        if hand.order.count > 1 { Button("Compare") { compare(id, cluster) } }
        Button("Large Preview") { preview.open(id, in: hand.order) }
        Divider()
        Button(cluster.kind == .duplicate ? "Not Duplicates – Hide This Group" : "Not Similar – Hide This Group") { model.dismissCluster(cluster) }
    }

    // MARK: Finished

    private var finished: some View {
        VStack(spacing: 8) {
            if model.analyzedCount == 0 {
                Text("Scan first").font(.largeTitle.bold())
                Text("Quick Sift goes through your duplicates and similar shots one group at a time. Scan your library to find them.")
                hero("Go to Overview") { model.selection = .overview }
            } else if model.marked.isEmpty {
                Text("All caught up").font(.largeTitle.bold())
                Text(session.skipped.isEmpty ? "There are no groups left to go through." : "You skipped \(SectionInfo.plural(session.skipped.count, "group")).")
            } else {
                Text(Format.bytes(model.markedBytes)).font(.system(size: 48, weight: .bold))
                Text("ready to clear. Nothing is deleted until you confirm.")
                hero("Review \(model.describe(Array(model.marked)).capitalized)") { model.selection = .marked }
            }
            if !session.skipped.isEmpty || session.canUndo {
                HStack(spacing: 12) {
                    if !session.skipped.isEmpty {
                        Button { session.revisitSkipped() } label: { Text("Go Through Skipped Again").foregroundStyle(.white) }
                            .buttonStyle(.glass).controlSize(.large)
                    }
                    if session.canUndo { undoButton }
                }
                .padding(.top, 6)
            }
        }
        .font(.title3)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }

    private func hero(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.headline).frame(minWidth: 190) }
            .buttonStyle(HeroButton(color: SkyAccents(phase).button))
            .keyboardShortcut(.defaultAction)
            .padding(.top, 14)
    }

    // MARK: Actions

    private func deal(showing id: String? = nil) { hand.deal(session, model, showing: id) }

    private func choose(_ id: String) {
        guard leaving == .no else { return }
        withAnimation(reduceMotion ? nil : .snappy) { hand.choose(id) }
    }

    private func compare(_ id: String?, _ cluster: PhotoCluster) {
        preview.compare = CompareSession(cluster, ids: hand.order, with: id, kept: hand.keep) { choose($0) }
    }

    private func settle(_ cluster: PhotoCluster) {
        leave(.kept, for: 0.38) { session.keep(hand.kept, in: cluster, model: model) }
    }

    private func skip(_ cluster: PhotoCluster) { leave(.skipped, for: 0.2) { session.skip(cluster) } }

    /// Records the choice at once, then lets the photos animate away before the next group comes in.
    private func leave(_ how: Leaving, for seconds: Double, record: () -> Void) {
        guard leaving == .no else { return }
        withAnimation(.easeIn(duration: seconds * 0.8)) { leaving = how }
        record()
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            withAnimation(.easeOut(duration: 0.28)) { deal(); leaving = .no }
        }
    }

    private func undo() {
        withAnimation(.easeOut(duration: 0.28)) { deal(showing: session.undo(model: model)) }
    }

    /// Width divided by height, within reason.
    private func ratio(_ id: String) -> CGFloat {
        guard let item = model.item(id) else { return 4 / 3 }
        return min(max(CGFloat(max(item.width, 1)) / CGFloat(max(item.height, 1)), 0.45), 2.4)
    }
}

/// Sizes for the big photo and the ones beside it, so everything fits and the big one is always clearly the biggest.
private struct StagePlan {
    static let gap: CGFloat = 24, tileGap: CGFloat = 12, noteGap: CGFloat = 7
    /// Room for two lines of ovals under the big photo, and under each of the others.
    static let tags: CGFloat = 56, notes: CGFloat = 40
    private static let details: CGFloat = 62

    let main: CGSize
    /// The big photo's column: a narrow photo still gets room for the text below it.
    let pane: CGFloat
    let others: [CGSize]
    let tile: CGFloat
    let columns: Int
    let side, sideHeight: CGFloat
    /// Between the big photo and the others.
    let space: CGFloat
    let scrolls, hasNotes: Bool

    init(area: CGSize, main ratio: CGFloat, others ratios: [CGFloat], hasNotes: Bool) {
        self.hasNotes = hasNotes
        let count = ratios.count
        columns = count > 3 ? 2 : 1
        let wide = min(max(area.width * 0.26, 150), 300), least = (count > 3 ? wide * 0.8 : wide).rounded(.down)
        let gaps = Self.tileGap * CGFloat(columns - 1)
        let room = CGSize(width: max(200, area.width - (count == 0 ? 0 : least * CGFloat(columns) + gaps + Self.gap)), height: max(160, area.height - Self.details - Self.tags))
        let width = min(room.width, room.height * ratio)
        main = CGSize(width: width.rounded(.down), height: (width / ratio).rounded(.down))
        pane = min(room.width, max(main.width, 260))

        // As large as the column and the height allow, but at most seven tenths of the big one.
        let rows = CGFloat((count + columns - 1) / max(columns, 1)), label = hasNotes ? Self.noteGap + Self.notes : 0
        let share = (area.height - Self.tileGap * (rows - 1)) / max(rows, 1) - label
        // When they'd get too small to judge, they fill the column and scroll instead.
        let most = share < 84 ? .infinity : share
        // Room the big photo leaves over goes to the others, so both line up with the edges of the page.
        let spare = ((area.width - pane - Self.gap - gaps) / CGFloat(columns)).rounded(.down)
        let widest = min(max(least, spare), main.width * 0.7, min(most, main.height * 0.7) * (ratios.max() ?? 1)).rounded(.down)
        // Narrow photos stay close to the big one, with enough width for the ovals under them.
        tile = max(widest, min(least, 170))
        side = count == 0 ? 0 : tile * CGFloat(columns) + gaps
        // A little left over would put both sides just off the edges of the page, so it goes in between.
        let left = area.width - pane - side - Self.gap
        space = Self.gap + (count > 0 && left > 0 && left < 110 ? left : 0)
        let limit = CGSize(width: min(tile, main.width * 0.7), height: min(most, main.height * 0.7))
        let sizes = ratios.map { r in
            let w = min(limit.width, limit.height * r)
            return CGSize(width: w.rounded(.down), height: (w / r).rounded(.down))
        }
        others = sizes
        let columns = columns
        let heights = stride(from: 0, to: count, by: columns).map { i in sizes[i..<min(i + columns, count)].map(\.height).max()! + label }
        let needed = heights.reduce(0, +) + Self.tileGap * CGFloat(max(0, heights.count - 1))
        scrolls = needed > area.height + 1
        // Its top lines up with the big photo's.
        sideHeight = scrolls ? area.height : max(needed, main.height + Self.details + Self.tags)
    }
}

/// The big photo, shown whole, outlined in green.
private struct StagePhoto: View {
    @Environment(AppModel.self) private var model
    let id: String
    let size: CGSize
    let label: String
    @State private var image: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        Color.white.opacity(0.08)
            .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.green, lineWidth: 4) }
            .overlay(alignment: .topLeading) {
                Label(label, systemImage: "star.fill")
                    .font(.callout.bold())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color(rgb: 0x187C35), in: Capsule())
                    .padding(12)
            }
            .overlay(alignment: .bottomLeading) { StageBadge(item: model.item(id), large: true).padding(12) }
            .modifier(Hovered(id: id))
            .task {
                guard let asset = model.asset(id) else { return }
                for await img in PhotoLibrary.shared.largeImages(for: asset, side: 2000) { image = img }
            }
    }
}

/// One of the others, with the number key that swaps it in.
private struct SmallPhoto: View {
    @Environment(AppModel.self) private var model
    let id: String
    let size: CGSize
    let number: Int
    let keep: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        AssetThumbnail(asset: model.asset(id), side: size.width, pixelHint: max(size.width, size.height), aspect: size.width / size.height)
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay { if keep { shape.strokeBorder(.green, lineWidth: 3) } }
            .overlay(alignment: .topLeading) {
                if number < 10 {
                    Text(number.formatted()).font(.callout.bold())
                        .frame(width: 22, height: 22).background(.black.opacity(0.6), in: Circle()).padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) { StageBadge(item: model.item(id)).padding(6) }
            .modifier(Hovered(id: id))
    }
}

/// Tells Space which photo the pointer is over.
private struct Hovered: ViewModifier {
    @Environment(PreviewController.self) private var preview
    let id: String
    func body(content: Content) -> some View {
        content.onHover { inside in
            if inside { preview.hoveredID = id } else if preview.hoveredID == id { preview.hoveredID = nil }
        }
        .onDisappear { if preview.hoveredID == id { preview.hoveredID = nil } }
    }
}

/// The ovals under one of the others. Leaves out the least telling ones when they don't all fit.
private struct SmallTags: View {
    let facts: [CopyFact]
    /// Just as true of the big photo, so it isn't a reason to prefer this one.
    let shared: Set<String>

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach((0..<facts.count).reversed(), id: \.self) { last in
                PackedRows(centered: true) {
                    ForEach(facts.prefix(last + 1), id: \.text) { fact in
                        Text(fact.text)
                            .font(.caption.weight(.semibold)).lineLimit(1)
                            .padding(.horizontal, 7).frame(height: 18)
                            .background(fact.good && !shared.contains(fact.text) ? Color(rgb: 0x187C35) : .white.opacity(0.16), in: Capsule())
                            .help(fact.help)
                    }
                }
            }
        }
    }
}

/// Video length or the Live Photo symbol.
private struct StageBadge: View {
    let item: PhotoItem?
    /// As tall as the Compare button beside it.
    var large = false

    var body: some View {
        if let item, item.isVideo || item.isLivePhoto {
            Label(item.isVideo ? Format.clock(item.duration) : "Live", systemImage: item.isVideo ? "play.fill" : "livephoto")
                .font((large ? Font.callout.weight(.semibold) : .caption.bold()).monospacedDigit()).lineLimit(1).fixedSize()
                .padding(.horizontal, large ? 11 : 7).frame(height: large ? 28 : 20)
                .background(.black.opacity(0.6), in: Capsule())
        }
    }
}
