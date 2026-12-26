import SwiftUI
import AVFoundation
import Photos
import SiftCore

/// Two copies of a photo, opened on top of each other.
struct CompareSession: Identifiable {
    let id = UUID()
    let cluster: PhotoCluster
    /// Everything that can be compared, the one being kept first.
    let ids: [String]
    /// The one to start with, next to the first.
    let second: String
    let kept: Set<String>
    /// In a series a photo is kept as well; of copies, instead.
    let keepsBoth: Bool
    let onKeep: (String) -> Void

    init?(_ cluster: PhotoCluster, ids: [String], with id: String? = nil, kept: Set<String>, keepsBoth: Bool = false, onKeep: @escaping (String) -> Void) {
        guard ids.count > 1 else { return nil }
        self.cluster = cluster; self.ids = ids; self.kept = kept; self.keepsBoth = keepsBoth; self.onKeep = onKeep
        second = id.flatMap { $0 != ids[0] && ids.contains($0) ? $0 : nil } ?? ids[1]
    }

    /// From a card with the whole group.
    @MainActor init?(_ cluster: PhotoCluster, with id: String? = nil, model: AppModel) {
        let series = cluster.kind == .similar
        self.init(cluster, ids: model.arranged(cluster), with: id, kept: Set(model.keepers(in: cluster)), keepsBoth: series) {
            if series { model.toggleKeeper($0, in: cluster) } else { model.setKeeper($0, in: cluster) }
        }
    }
}

/// The two pictures, then what is known about each one right below its side.
struct CompareContent: View {
    @Environment(AppModel.self) private var model
    let session: CompareSession
    @State private var second: String
    @State private var kept: Set<String>
    /// The one a new choice takes over from.
    @State private var main: String

    init(session: CompareSession) {
        self.session = session
        _second = State(initialValue: session.second)
        _kept = State(initialValue: session.kept)
        _main = State(initialValue: session.ids[0])
    }

    var body: some View {
        let first = session.ids[0]
        VStack(spacing: 14) {
            CompareStage(first: first, second: second, firstLabel: label(first), secondLabel: label(second),
                         firstKept: kept.contains(first), secondKept: kept.contains(second))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if session.ids.count > 2 { choices }
            HStack(alignment: .top, spacing: 14) {
                side(first)
                side(second)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .sensoryFeedback(.selection, trigger: kept)
    }

    private func label(_ id: String) -> String {
        kept.contains(id) ? "Keeping" : session.cluster.kind == .duplicate ? "Copy" : "Other"
    }

    /// Which of the others is on the right.
    private var choices: some View {
        HStack(spacing: 10) {
            Text("Compare with").font(.footnote).foregroundStyle(.secondary).fixedSize()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(session.ids.dropFirst(), id: \.self) { id in
                        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                        Button { second = id } label: {
                            thumb(id)
                                .frame(width: 44, height: 44).clipShape(shape)
                                .overlay { if id == second { shape.strokeBorder(.tint, lineWidth: 3) } }
                                .opacity(id == second ? 1 : 0.6)
                                .contentShape(shape)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Photo \((session.ids.firstIndex(of: id) ?? 0) + 1) of \(session.ids.count)")
                        .accessibilityAddTraits(id == second ? .isSelected : [])
                    }
                }
            }
        }
        .frame(height: 44)
    }

    @ViewBuilder private func thumb(_ id: String) -> some View {
        #if canImport(AppKit)
        AssetThumbnail(asset: model.asset(id), side: 44, pixelHint: 100)
        #else
        PhoneThumb(asset: model.asset(id), points: 60)
        #endif
    }

    private func side(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                FittingDate(date: model.item(id)?.created).font(.subheadline.weight(.semibold))
                Text(model.specs(id)).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            CopyTags(facts: model.facts(id, in: session.cluster))
            Spacer(minLength: 0)
            // Both sides keep the button's exact height, so they stay level.
            keepButton(id)
                .opacity(kept.contains(id) ? 0 : 1)
                .disabled(kept.contains(id))
                .accessibilityHidden(kept.contains(id))
                .overlay(alignment: .leading) {
                    if kept.contains(id) {
                        Label("Keeping", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func keepButton(_ id: String) -> some View {
        Button { keep(id) } label: {
            Text(session.keepsBoth ? "Keep Too" : "Keep This One").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
        }
        #if canImport(AppKit)
        .buttonStyle(.borderedProminent)
        #else
        .buttonStyle(.glassProminent)
        #endif
        .skyFill()
        .controlSize(.large)
    }

    private func keep(_ id: String) {
        session.onKeep(id)
        withAnimation(.snappy) {
            if !session.keepsBoth { kept.remove(main) }
            kept.insert(id); main = id
        }
    }
}

/// Both pictures in the same frame, one on each side of a line you drag. Zooming in moves them together.
private struct CompareStage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let first: String, second: String
    let firstLabel: String, secondLabel: String
    let firstKept: Bool, secondKept: Bool

    /// Where the line is, from 0 at the left to 1 at the right.
    @State private var split: CGFloat = 0.8
    @State private var zoom: CGFloat = 1
    @State private var offset = CGSize.zero
    @State private var drag: Drag?
    @State private var pinchedFrom: CGFloat?
    @State private var players: (first: AVPlayer, second: AVPlayer)?

    private enum Drag { case line, picture(from: CGSize) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        GeometryReader { geo in
            let size = geo.size, x = size.width * split
            ZStack {
                Color.black
                layer(first, players?.first)
                layer(second, players?.second)
                    .mask { Rectangle().padding(.leading, x) }
            }
            .overlay(alignment: .topLeading) { tag(firstLabel, firstKept, fits: x) }
            .overlay(alignment: .topTrailing) { tag(secondLabel, secondKept, fits: size.width - x) }
            .clipShape(shape)
            .overlay { line(height: size.height).position(x: x, y: size.height / 2) }
            .contentShape(Rectangle())
            .gesture(dragging(size))
            .simultaneousGesture(pinching(size))
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                withAnimation(.snappy) {
                    if zoom > 1 { zoom = 1; offset = .zero } else {
                        zoom = 3
                        offset = limited(CGSize(width: (size.width / 2 - tap.location.x) * 2, height: (size.height / 2 - tap.location.y) * 2), size)
                    }
                }
            })
        }
        .aspectRatio(aspect, contentMode: .fit)
        #if canImport(AppKit)
        // Works on the first try, also when another window was in front.
        .allowsWindowActivationEvents(true)
        .background {
            Group {
                Button("Move Line Left") { nudge(-0.05) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("Move Line Right") { nudge(0.05) }.keyboardShortcut(.rightArrow, modifiers: [])
            }
            .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        #endif
        // The line glides in, so it's clear that it moves.
        .onAppear { withAnimation(reduceMotion ? nil : .spring(duration: 0.9, bounce: 0.2).delay(0.25)) { split = 0.5 } }
        .onChange(of: second) { zoom = 1; offset = .zero }
        .task(id: "\(first)|\(second)") { await playTogether() }
    }

    private var aspect: CGFloat {
        guard let item = model.item(first), item.width > 0, item.height > 0 else { return 4 / 3 }
        return min(max(CGFloat(item.width) / CGFloat(item.height), 0.4), 3)
    }

    private func layer(_ id: String, _ player: AVPlayer?) -> some View {
        ComparePicture(id: id, player: player).id(id)
            .scaleEffect(zoom).offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func line(height: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(.white).frame(width: 3, height: height).shadow(color: .black.opacity(0.4), radius: 3)
            Image(systemName: "chevron.left.chevron.right")
                .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .glassEffect(.regular.interactive(), in: .circle)
                .environment(\.colorScheme, .dark)
        }
        .accessibilityElement()
        .accessibilityLabel("Dividing line")
        .accessibilityValue("\(Int(split * 100)) percent")
        .accessibilityAdjustableAction { nudge($0 == .increment ? 0.1 : -0.1) }
    }

    private func nudge(_ by: CGFloat) { withAnimation(.snappy(duration: 0.15)) { split = min(1, max(0, split + by)) } }

    /// Fades out before the line reaches it.
    private func tag(_ text: String, _ kept: Bool, fits width: CGFloat) -> some View {
        Text(text)
            .font(.footnote.bold()).foregroundStyle(.white).lineLimit(1).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(kept ? Color(rgb: 0x187C35) : .black.opacity(0.6), in: Capsule())
            .padding(10)
            .opacity(width > 110 ? 1 : 0)
            .animation(.easeOut(duration: 0.15), value: width > 110)
            .allowsHitTesting(false)
    }

    // MARK: Gestures

    /// Moves the line. Zoomed in, only near the line; anywhere else moves the pictures.
    private func dragging(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                guard pinchedFrom == nil else { return }
                if drag == nil {
                    let near = abs(v.startLocation.x - size.width * split) < 30
                    drag = zoom == 1 || near ? .line : .picture(from: offset)
                }
                switch drag {
                case .line: split = min(1, max(0, v.location.x / max(size.width, 1)))
                case .picture(let from):
                    offset = limited(CGSize(width: from.width + v.translation.width, height: from.height + v.translation.height), size)
                case nil: break
                }
            }
            .onEnded { _ in drag = nil }
    }

    private func pinching(_ size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let from = pinchedFrom ?? zoom
                pinchedFrom = from; drag = nil
                let next = min(8, max(1, from * v.magnification))
                // Keeps the middle of the view where it is.
                offset = limited(CGSize(width: offset.width * next / zoom, height: offset.height * next / zoom), size, zoom: next)
                zoom = next
            }
            .onEnded { _ in pinchedFrom = nil }
    }

    /// Never far enough to show what's beyond the picture's edge.
    private func limited(_ o: CGSize, _ size: CGSize, zoom: CGFloat? = nil) -> CGSize {
        let room = ((zoom ?? self.zoom) - 1) / 2
        return CGSize(width: min(size.width * room, max(-size.width * room, o.width)),
                      height: min(size.height * room, max(-size.height * room, o.height)))
    }

    // MARK: Videos

    /// Plays both videos silently at the same moment, over and over.
    private func playTogether() async {
        players = nil
        guard model.item(first)?.isVideo == true, model.item(second)?.isVideo == true,
              let a = model.asset(first), let b = model.asset(second) else { return }
        async let one = PhotoLibrary.shared.playerItem(for: a)
        async let two = PhotoLibrary.shared.playerItem(for: b)
        guard let itemA = await one, let itemB = await two, !Task.isCancelled else { return }
        let pair = (first: AVPlayer(playerItem: itemA), second: AVPlayer(playerItem: itemB))
        for player in [pair.first, pair.second] {
            player.isMuted = true
            player.automaticallyWaitsToMinimizeStalling = false   // needed to start both at an exact time
        }
        defer { pair.first.pause(); pair.second.pause() }
        while itemA.status != .readyToPlay || itemB.status != .readyToPlay {
            if itemA.status == .failed || itemB.status == .failed || Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(60))
        }
        players = pair
        let length = max(1, min(itemA.duration.seconds, itemB.duration.seconds))
        while !Task.isCancelled {
            await pair.first.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            await pair.second.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            let start = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(seconds: 0.2, preferredTimescale: 600)
            pair.first.setRate(1, time: .zero, atHostTime: start)
            pair.second.setRate(1, time: .zero, atHostTime: start)
            try? await Task.sleep(for: .seconds(length + 0.5))
        }
    }
}

/// One of the two pictures, shown whole. Videos start as a still.
private struct ComparePicture: View {
    @Environment(AppModel.self) private var model
    let id: String
    let player: AVPlayer?
    @State private var image: PlatformImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image { Image(platform: image).resizable().interpolation(.high).scaledToFit() }
            else if failed { Label("Couldn't be loaded", systemImage: "exclamationmark.icloud").foregroundStyle(.white) }
            else { ProgressView().environment(\.colorScheme, .dark) }
            if let player { SilentVideo(player: player).veiledWhenTesting("Video playing") }
        }
        .task {
            guard let asset = model.asset(id) else { failed = true; return }
            for await img in PhotoLibrary.shared.largeImages(for: asset, side: 3000) { image = img }
            if image == nil, !Task.isCancelled { failed = true }
        }
    }
}

private extension Image {
    init(platform image: PlatformImage) {
        #if canImport(AppKit)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}
