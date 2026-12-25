import AVFoundation
import Photos
import PhotosUI
import SwiftUI

#if canImport(AppKit)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

/// Shows a Live Photo and plays it while `playing` is true. Without `loops`, `playing` turns false at the end.
struct LivePhotoPlayer: PlatformViewRepresentable {
    let photo: PHLivePhoto
    @Binding var playing: Bool
    var loops = false
    var muted = false

    @MainActor
    final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var parent: LivePhotoPlayer
        /// What the view was last told to do, so SwiftUI updates don't restart it.
        var isRunning = false
        init(_ parent: LivePhotoPlayer) { self.parent = parent }

        func apply(to view: PHLivePhotoView) {
            if view.livePhoto !== parent.photo { view.livePhoto = parent.photo; isRunning = false }
            view.isMuted = parent.muted || PhotoLibrary.hidesPhotos
            guard parent.playing != isRunning else { return }
            isRunning = parent.playing
            if isRunning { view.startPlayback(with: .full) } else { view.stopPlayback() }
            log(isRunning ? "asked to play" : "asked to stop")
        }

        private let created = Date()
        /// Layout tests only.
        private func log(_ text: String) {
            guard PhotoLibrary.hidesPhotos else { return }
            print("Live Photo \(text) after \(String(format: "%.1f", Date().timeIntervalSince(created)))s")
        }

        /// Also called when the iPhone's own press-and-hold gesture starts it.
        func livePhotoView(_ view: PHLivePhotoView, willBeginPlaybackWith style: PHLivePhotoViewPlaybackStyle) {
            log("began")
            guard style == .full, !isRunning else { return }
            isRunning = true
            parent.playing = true
        }

        func livePhotoView(_ view: PHLivePhotoView, didEndPlaybackWith style: PHLivePhotoViewPlaybackStyle) {
            log("ended")
            guard isRunning else { return }
            if parent.loops, parent.playing { view.startPlayback(with: .full); return }
            isRunning = false
            parent.playing = false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func make(_ context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.delegate = context.coordinator
        #if canImport(AppKit)
        view.contentMode = .aspectFit
        view.livePhotoBadgeView?.isHidden = true   // Sift shows its own button
        #else
        view.contentMode = .scaleAspectFit
        #endif
        return view
    }

    private func update(_ view: PHLivePhotoView, _ context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(to: view)
        #if canImport(AppKit)
        view.livePhotoBadgeView?.isHidden = true
        #endif
    }

    #if canImport(AppKit)
    func makeNSView(context: Context) -> PHLivePhotoView { make(context) }
    func updateNSView(_ view: PHLivePhotoView, context: Context) { update(view, context) }
    static func dismantleNSView(_ view: PHLivePhotoView, coordinator: Coordinator) { view.delegate = nil; view.stopPlayback() }
    #else
    func makeUIView(context: Context) -> PHLivePhotoView { make(context) }
    func updateUIView(_ view: PHLivePhotoView, context: Context) { update(view, context) }
    static func dismantleUIView(_ view: PHLivePhotoView, coordinator: Coordinator) { view.delegate = nil; view.stopPlayback() }
    #endif
}

/// The "LIVE" button on a large photo. Click it to play or stop.
struct LiveBadge: View {
    var playing: Bool
    var loading: Bool
    var failed = false
    /// Just the symbol, for narrow photos.
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                ZStack {
                    Image(systemName: playing ? "stop.fill" : "livephoto").opacity(loading ? 0 : 1)
                    if loading { ProgressView().controlSize(.mini).environment(\.colorScheme, .dark) }
                }
                .frame(width: 16, height: 16)
                if !compact { Text(failed ? "Couldn't load · Try again" : "LIVE") }
            }
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 11)
            .frame(height: 30)
            // Gray rather than black, so it still looks like a button next to a photo on the black background.
            .background(Color(white: 0.2).opacity(0.85), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
            .foregroundStyle(.white)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Stop Live Photo" : "Play Live Photo")
    }
}

/// Just the picture of a video, without controls.
struct SilentVideo: PlatformViewRepresentable {
    let player: AVPlayer

    #if canImport(AppKit)
    final class LayerView: NSView {
        let playerLayer = AVPlayerLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            layer = playerLayer
            wantsLayer = true
        }
        required init?(coder: NSCoder) { nil }
    }
    func makeNSView(context: Context) -> LayerView { let view = LayerView(); view.playerLayer.player = player; return view }
    func updateNSView(_ view: LayerView, context: Context) { view.playerLayer.player = player }
    #else
    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        (view.layer as? AVPlayerLayer)?.player = player
        return view
    }
    func updateUIView(_ view: LayerView, context: Context) { (view.layer as? AVPlayerLayer)?.player = player }
    #endif
}

extension View {
    /// Layout tests only: covers moving pictures with a plain colour, like the colour blocks used for photos.
    @ViewBuilder func veiledWhenTesting(_ label: String) -> some View {
        if PhotoLibrary.hidesPhotos {
            overlay { ZStack { Color.teal; Text(label).font(.title3.bold()).foregroundStyle(.white) }.allowsHitTesting(false) }
        } else { self }
    }
}
