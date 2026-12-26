import SwiftUI
import Photos
import AVFoundation
import SiftCore

/// The photo being held down, and where its tile is in the window.
struct Peek: Equatable {
    let id: String
    let tile: CGRect
}

/// Click marks the photo. Holding the button down shows a larger version until you let go, and never marks it.
struct HoldToPeek: ViewModifier {
    @Environment(PreviewController.self) private var preview
    let id: String
    let label: String
    let onClick: () -> Void
    @GestureState private var pressing = false
    @State private var didPeek = false
    @State private var timer: Task<Void, Never>?

    private static let holdTime = Duration.milliseconds(280)

    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($pressing) { _, state, _ in state = true }
                            .onEnded { value in
                                // Letting go after a look, or after dragging away, isn't a click.
                                guard !didPeek, abs(value.translation.width) < 8, abs(value.translation.height) < 8 else { return }
                                onClick()
                            }
                    )
                    // `pressing` also resets when the system cancels the press, so the preview can't get stuck open.
                    .onChange(of: pressing) { _, down in
                        timer?.cancel()
                        guard down else { close(); return }
                        didPeek = false
                        timer = Task {
                            try? await Task.sleep(for: Self.holdTime)
                            guard !Task.isCancelled else { return }
                            didPeek = true
                            withAnimation(.spring(duration: 0.28, bounce: 0.15)) {
                                preview.peek = Peek(id: id, tile: geo.frame(in: .global))
                            }
                        }
                    }
            }
        }
        .onDisappear { timer?.cancel(); close() }
        // One element exactly as big as the tile, so it never covers the buttons on it or the photo next to it.
        .contentShape(.accessibility, Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onClick() }
    }

    private func close() {
        guard preview.peek?.id == id else { return }
        withAnimation(.easeOut(duration: 0.16)) { preview.peek = nil }
    }
}

/// Draws the held photo over the window, growing out of its tile.
struct PeekOverlay: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewController.self) private var preview

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                if let peek = preview.peek {
                    let tile = peek.tile.offsetBy(dx: -origin.x, dy: -origin.y)
                    let frame = Self.frame(aspect: aspect(peek.id), tile: tile, in: geo.size)
                    Color.black.opacity(0.28).ignoresSafeArea().transition(.opacity)
                    PeekView(id: peek.id)
                        .frame(width: frame.width, height: frame.height)
                        .transition(.scale(scale: max(0.2, min(0.9, tile.width / frame.width)),
                                           anchor: UnitPoint(x: (tile.midX - frame.minX) / frame.width, y: (tile.midY - frame.minY) / frame.height))
                            .combined(with: .opacity))
                        .offset(x: frame.minX, y: frame.minY)
                        .id(peek.id)
                }
            }
        }
        .allowsHitTesting(false)   // the press belongs to the tile underneath
    }

    private func aspect(_ id: String) -> CGFloat {
        guard let item = model.item(id), item.width > 0, item.height > 0 else { return 4 / 3 }
        return CGFloat(item.width) / CGFloat(item.height)
    }

    /// Up to about half of the window, centred on the tile but never past the window's edges.
    static func frame(aspect: CGFloat, tile: CGRect, in window: CGSize) -> CGRect {
        let margin: CGFloat = 16
        let maxW = min(window.width * 0.5, 680), maxH = min(window.height * 0.66, 600)
        var w = maxW, h = w / aspect
        if h > maxH { h = maxH; w = h * aspect }
        // Very long or wide pictures keep a readable width; the rest shows as black bars.
        w = max(w, min(180, maxW)); h = max(h, min(140, maxH))
        let x = min(max(tile.midX - w / 2, margin), max(margin, window.width - w - margin))
        let y = min(max(tile.midY - h / 2, margin), max(margin, window.height - h - margin))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

/// The larger version itself: a photo, or a video or Live Photo playing without sound.
private struct PeekView: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var image: NSImage?
    @State private var player: AVPlayer?
    @State private var live: PHLivePhoto?
    @State private var livePlaying = true
    @State private var waiting = false

    var body: some View {
        let item = model.item(id)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            Color.black
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            if let player { SilentVideo(player: player).veiledWhenTesting("Video playing") }
            if let live { LivePhotoPlayer(photo: live, playing: $livePlaying, loops: true, muted: true).veiledWhenTesting("Live Photo playing") }
        }
        .overlay(alignment: .topLeading) {
            if let item, item.isVideo || item.isLivePhoto {
                HStack(spacing: 5) {
                    if waiting { ProgressView().controlSize(.mini).environment(\.colorScheme, .dark) }
                    else { Image(systemName: item.isVideo ? "play.fill" : "livephoto") }
                    Text(item.isVideo ? Format.clock(item.duration) : "LIVE")
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9).frame(height: 24)
                .background(.black.opacity(0.6), in: Capsule())
                .foregroundStyle(.white)
                .padding(10)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 1) }
        .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        .task {
            guard let asset = model.asset(id) else { return }
            // The tile's own picture is already in memory, so something shows at once.
            image = await PhotoLibrary.shared.thumbnail(for: asset, pixels: 400)
            waiting = asset.mediaType == .video || asset.mediaSubtypes.contains(.photoLive)
            async let moving: Void = loadMoving(asset)
            for await img in PhotoLibrary.shared.largeImages(for: asset, side: 1500) { image = img }
            await moving
        }
        .onDisappear { player?.pause() }
    }

    private func loadMoving(_ asset: PHAsset) async {
        defer { waiting = false }
        if asset.mediaType == .video {
            guard let item = await PhotoLibrary.shared.playerItem(for: asset), !Task.isCancelled else { return }
            let p = AVPlayer(playerItem: item)
            p.isMuted = true
            player = p
            p.play()
        } else if asset.mediaSubtypes.contains(.photoLive) {
            live = await PhotoLibrary.shared.livePhoto(for: asset, side: 1500)
        }
    }
}
