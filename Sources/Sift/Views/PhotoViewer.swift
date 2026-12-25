import SwiftUI
import Photos
import AVKit
import SiftCore

/// Large preview with keyboard navigation: ← → to move, D or ⌫ to mark/unmark, L to play a Live Photo, Esc to close.
struct PhotoViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var session: PreviewSession
    @State private var image: NSImage?
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var attempt = 0
    @State private var live: PHLivePhoto?
    @State private var livePlaying = false
    @State private var liveFailed = false
    /// Play as soon as it has loaded.
    @State private var liveWanted = false

    private var id: String { session.ids[session.index] }

    var body: some View {
        let marked = model.isMarked(id)
        HStack(spacing: 0) {
            stage(marked: marked)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            infoPanel(marked: marked)
                .frame(width: 270)
        }
        .task(id: "\(id)|\(attempt)") {
            image = nil; failed = false; live = nil; livePlaying = false; liveWanted = false; liveFailed = false
            player?.pause(); player = nil
            guard let asset = model.asset(id) else { return }
            if asset.mediaType == .video {
                // Show a still frame first, then swap in the player once the video is ready.
                let frames = Task { @MainActor in
                    for await img in PhotoLibrary.shared.largeImages(for: asset, side: 1600) { image = img }
                }
                defer { frames.cancel() }
                if let item = await PhotoLibrary.shared.playerItem(for: asset), !Task.isCancelled {
                    let p = AVPlayer(playerItem: item)
                    p.isMuted = PhotoLibrary.hidesPhotos
                    player = p
                    p.play()
                } else if !Task.isCancelled { failed = true }
            } else {
                for await img in PhotoLibrary.shared.largeImages(for: asset, side: 2400) { image = img }
                if image == nil, !Task.isCancelled { failed = true }
            }
        }
        // Gets a Live Photo's video ready once you stay on it, or right away when you ask to play it.
        .task(id: "\(id)|\(attempt)|\(liveWanted)") {
            guard model.item(id)?.isLivePhoto == true, live == nil, let asset = model.asset(id) else { return }
            if !liveWanted { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled else { return }
            let photo = await PhotoLibrary.shared.livePhoto(for: asset, side: 2400)
            guard !Task.isCancelled else { return }
            live = photo
            if liveWanted {
                liveWanted = false
                livePlaying = photo != nil
                liveFailed = photo == nil
            }
        }
        .onDisappear { player?.pause() }
    }

    /// The photo or video on a neutral background, so even a black photo has visible edges and its outline follows it.
    private func stage(marked: Bool) -> some View {
        let item = model.item(id), isVideo = item?.isVideo == true
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack {
            Color.black
                .overlay {
                    if let player {
                        VideoPlayer(player: player).blur(radius: PhotoLibrary.hidesPhotos ? 70 : 0)
                    } else if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .overlay {
                                if let live {
                                    LivePhotoPlayer(photo: live, playing: $livePlaying)
                                        .opacity(livePlaying ? 1 : 0)
                                        .overlay { if livePlaying { Color.clear.veiledWhenTesting("Live Photo playing") } }
                                        .allowsHitTesting(false)
                                }
                            }
                    }
                }
                .clipShape(shape)
                .overlay { shape.strokeBorder(marked ? Color.red : Color.primary.opacity(0.12), lineWidth: marked ? 4 : 1) }
                .aspectRatio(aspect, contentMode: .fit)
                .contentShape(shape)
                .gesture(holdToPlay, isEnabled: item?.isLivePhoto == true)
                // Inside the photo's corner; only the symbols when the photo is too narrow for the words.
                .overlay(alignment: .topLeading) {
                    ViewThatFits(in: .horizontal) {
                        badges(live: item?.isLivePhoto == true && !failed, marked: marked, compact: false)
                        badges(live: item?.isLivePhoto == true && !failed, marked: marked, compact: true)
                    }
                    .padding(14)
                }
                .overlay(alignment: .bottom) {
                    if isBlack {
                        ViewThatFits(in: .horizontal) {
                            Label("This photo really is this dark", systemImage: "moon.fill").fixedSize()
                            Image(systemName: "moon.fill")
                        }
                        .font(.callout)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(.white.opacity(0.16), in: Capsule()).foregroundStyle(.white.opacity(0.9))
                        .padding(14)
                        .allowsHitTesting(false)
                    }
                }
                .opacity(image == nil && player == nil ? 0 : 1)

            if failed {
                VStack(spacing: 10) {
                    Label(isVideo ? "This video couldn't be loaded" : "This photo couldn't be loaded", systemImage: "exclamationmark.icloud")
                    Text("It may still be downloading from iCloud.").font(.callout).opacity(0.7)
                    Button("Try Again") { attempt += 1 }
                }
                .foregroundStyle(.white)
                .padding(20)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            } else if image == nil && player == nil {
                ProgressView().controlSize(.large)
            } else if isVideo, player == nil {
                ProgressView().controlSize(.large).environment(\.colorScheme, .dark).padding(16).background(.black.opacity(0.5), in: Circle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func badges(live: Bool, marked: Bool, compact: Bool) -> some View {
        HStack(spacing: 8) {
            if live {
                LiveBadge(playing: livePlaying, loading: liveWanted, failed: liveFailed, compact: compact) { toggleLive() }
                    .help("Play the Live Photo (L), or hold the mouse button down on it")
            }
            if marked {
                HStack(spacing: 5) {
                    Image(systemName: "trash.fill")
                    if !compact { Text("Marked for deletion") }
                }
                .font(.callout.weight(.semibold))
                .padding(.horizontal, 11).frame(height: 30)
                .background(.red, in: Capsule()).foregroundStyle(.white)
                .allowsHitTesting(false)
            }
        }
        .lineLimit(1).fixedSize()
    }

    /// So dark that the preview would look like it failed to load.
    private var isBlack: Bool {
        guard let m = model.record(id)?.metrics, model.item(id)?.isVideo == false else { return false }
        return m.meanLuma < 0.05 && m.p95Luma < 0.15
    }

    private var aspect: CGFloat {
        if let size = image?.size, size.width > 0, size.height > 0 { return size.width / size.height }
        guard let item = model.item(id), item.width > 0, item.height > 0 else { return 4 / 3 }
        return CGFloat(item.width) / CGFloat(item.height)
    }

    private func toggleLive() {
        if livePlaying { livePlaying = false }
        else if live != nil { livePlaying = true }
        else { liveFailed = false; liveWanted.toggle() }
    }

    /// Plays the Live Photo while the mouse button is down on it, like in Photos.
    private var holdToPlay: some Gesture {
        LongPressGesture(minimumDuration: 0.2)
            .onEnded { _ in if live != nil { livePlaying = true } else { liveWanted = true } }
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onEnded { _ in livePlaying = false; liveWanted = false }
    }

    private func move(_ delta: Int) {
        let next = session.index + delta
        guard session.ids.indices.contains(next) else { return }
        session.index = next
    }

    @ViewBuilder
    private func infoPanel(marked: Bool) -> some View {
        let item = model.item(id), record = model.record(id), score = model.score(id)
        ScrollView {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { move(-1) } label: { Label("Previous", systemImage: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(session.index == 0)
                Button { move(1) } label: { Label("Next", systemImage: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(session.index >= session.ids.count - 1)
                Text("\((session.index + 1).formatted()) of \(session.ids.count.formatted())")
                    .font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help("Close (Esc)")
            }
            .labelStyle(.iconOnly)
            .controlSize(.large)

            Button { model.toggle(id) } label: {
                Label(marked ? "Unmark" : "Mark for Deletion", systemImage: marked ? "arrow.uturn.backward" : "trash")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .modifier(MarkButtonLook(marked: marked))
            .keyboardShortcut("d", modifiers: [])

            Button {
                model.toggle(id)
                if !model.isMarked(id) { return }
                move(1)
            } label: { Text("Mark & Next").frame(maxWidth: .infinity) }
            .controlSize(.large)
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(marked)

            Divider()

            Group {
                info("Date", item?.created.map { Format.date.string(from: $0) } ?? "Unknown")
                info("File", record?.filename.isEmpty == false ? record!.filename : "—")
                if let item { info("Size", "\(item.width) × \(item.height)" + (record.map { $0.fileSize > 0 ? " · \(Format.bytes($0.fileSize))" : "" } ?? "")) }
                if let item, item.isFavorite { info("Favorite", "Yes") }
                if let item, item.hasAdjustments { info("Edited", "Yes") }
            }

            if let record {
                Divider()
                Text("Analysis").font(.subheadline.bold())
                meter("Brightness", Double(record.metrics.meanLuma))
                meter("Sharpness", record.blur.map { 1 - max(0, Double($0.smear) - 0.12) / 0.6 } ?? min(1, log10(Double(max(1, record.metrics.sharpness))) / 3.3))
                if let a = record.aesthetics { meter("Quality (Apple)", Double((a + 1) / 2)) }
                if let score {
                    let flags = JunkKind.allCases.filter { score[$0] >= 0.5 }.map(\.title)
                    if !flags.isEmpty { info("Looks", flags.joined(separator: ", ")) }
                }
            }
            Button { Task { await model.toggleFavorite(id) } } label: {
                Label(item?.isFavorite == true ? "Remove from Favorites" : "Add to Favorites",
                      systemImage: item?.isFavorite == true ? "heart.slash" : "heart")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
        }
        .padding(16)
        }
        .frame(maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) { keys(live: item?.isLivePhoto == true) }
        .background(.background)
    }

    /// The keyboard shortcuts, always visible at the bottom of the panel.
    private func keys(live: Bool) -> some View {
        FlowLayout(spacing: 8) {
            key("← →", "Move")
            key("D", "Mark")
            key("⌫", "Mark & Next")
            if live { key("L", "Play Live") }
            key("esc", "Close")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.background)
        .overlay(alignment: .top) { Rectangle().fill(.separator).frame(height: 1) }
        .background {
            // Invisible, so the shortcut works no matter which badge is showing.
            Button("Play Live Photo") { toggleLive() }
                .keyboardShortcut("l", modifiers: []).disabled(!live)
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func key(_ symbol: String, _ name: String) -> some View {
        HStack(spacing: 4) {
            Text(symbol).font(.caption2.weight(.semibold))
                .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 17)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(name).font(.caption2).foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    private func info(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout).textSelection(.enabled).lineLimit(2)
        }
    }

    private func meter(_ label: String, _ value: Double) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
            ProgressView(value: max(0, min(1, value)))
        }
    }
}

/// Red while it would mark, plain once it would unmark.
private struct MarkButtonLook: ViewModifier {
    let marked: Bool
    func body(content: Content) -> some View {
        if marked { content.buttonStyle(.bordered) } else { content.buttonStyle(.borderedProminent).tint(.red) }
    }
}
