import SwiftUI
import Photos
import AVKit
import SiftCore

/// A PhotoKit thumbnail, square unless told otherwise, that fills the width it is given.
struct PhoneThumb: View {
    let asset: PHAsset?
    var points: CGFloat = 130
    var contentMode: ContentMode = .fill
    var aspect: CGFloat = 1
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                ZStack {
                    Rectangle().fill(Color(.secondarySystemBackground))
                    if let image {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                    }
                }
            }
            .clipped()
            .task(id: asset?.localIdentifier) {
                guard let asset else { return }
                if let img = await PhotoLibrary.shared.thumbnail(for: asset, pixels: points * scale), !Task.isCancelled {
                    image = img
                }
            }
    }
}

/// One photo. Tap marks it for deletion; press and hold for a preview and more choices.
struct PhoneTile: View {
    @Environment(AppModel.self) private var model
    @Environment(ViewerState.self) private var viewer
    let id: String
    let list: [String]
    var points: CGFloat = 130
    var cornerRadius: CGFloat = 0
    var badge: String? = nil
    var isKeeper = false
    var cluster: PhotoCluster? = nil
    var onDismiss: (() -> Void)? = nil
    var dismissTitle = "Not Junk – Hide"

    var body: some View {
        let marked = model.isMarked(id)
        let item = model.item(id)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        PhoneThumb(asset: model.asset(id), points: points)
            .overlay { if marked { Color.black.opacity(0.3) } }
            .clipShape(shape)
            .overlay {
                if marked || isKeeper {
                    shape.strokeBorder(marked ? Color.red : Color.green, lineWidth: 3)
                }
            }
            .overlay(alignment: .topLeading) {
                WrapLayout(spacing: 3) {
                    if isKeeper { pill(keeperLabel, "star.fill", .green) }
                    if let badge { pill(badge, nil, .black.opacity(0.55)) }
                    if item?.isFavorite == true { pill(nil, "heart.fill", .pink) }
                }
                .padding(5)
            }
            .overlay(alignment: .bottomLeading) {
                if let item, item.isVideo {
                    pill(Format.clock(item.duration), "play.fill", .black.opacity(0.55)).padding(5)
                } else if item?.isLivePhoto == true {
                    pill(nil, "livephoto", .black.opacity(0.55)).padding(5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if marked {
                    Image(systemName: "trash.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                        .font(.system(size: 24, weight: .medium))
                        .padding(5)
                }
            }
            .contentShape(shape)
            .onTapGesture { model.toggle(id) }
            .sensoryFeedback(.selection, trigger: marked)
            .contextMenu {
                Button(marked ? "Unmark" : "Mark for Deletion", systemImage: marked ? "arrow.uturn.backward" : "trash") {
                    model.toggle(id)
                }
                Button("View Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { viewer.open(id, in: list) }
                Button(item?.isFavorite == true ? "Remove from Favorites" : "Add to Favorites",
                       systemImage: item?.isFavorite == true ? "heart.slash" : "heart") {
                    Task { await model.toggleFavorite(id) }
                }
                if let cluster {
                    Button("Compare", systemImage: "square.split.2x1") { viewer.compare = CompareSession(cluster, with: id, model: model) }
                    if cluster.kind == .similar {
                        if !isKeeper {
                            Button("Keep This One Too", systemImage: "star") { model.toggleKeeper(id, in: cluster) }
                        } else if model.keepers(in: cluster).count > 1 {
                            Button("Don't Keep This One", systemImage: "star.slash") { model.toggleKeeper(id, in: cluster) }
                        }
                        Button("Keep Only This One", systemImage: "star.circle") { model.setKeeper(id, in: cluster) }
                    } else if !isKeeper {
                        Button("Keep This One Instead", systemImage: "star") { model.setKeeper(id, in: cluster) }
                    }
                    if model.isKeeperOverridden(cluster) {
                        Button("Go Back to Sift's Suggestion", systemImage: "arrow.uturn.backward") { model.resetKeeper(in: cluster) }
                    }
                }
                if let onDismiss {
                    Button(dismissTitle, systemImage: "eye.slash", action: onDismiss)
                }
            } preview: {
                // The preview is hosted outside this view tree, so it doesn't inherit the environment.
                PreviewImage(id: id).environment(model)
            }
    }

    /// "Best" for the top pick, "Keep" for further ones in a series.
    private var keeperLabel: String {
        guard let cluster, cluster.kind == .similar, model.keepers(in: cluster).first != id else { return "Best" }
        return "Keep"
    }

    private func pill(_ text: String?, _ symbol: String?, _ color: Color) -> some View {
        HStack(spacing: 2) {
            if let symbol { Image(systemName: symbol) }
            if let text { Text(text) }
        }
        .lineLimit(1)
        .font(.system(size: 10, weight: .bold))
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(color, in: Capsule())
        .foregroundStyle(.white)
    }
}

/// The large image shown when you press and hold a photo. Videos and Live Photos play silently.
struct PreviewImage: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var live: PHLivePhoto?
    @State private var livePlaying = true

    var body: some View {
        let size = fitted
        ZStack {
            Rectangle().fill(.black)
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            if let player { SilentVideo(player: player).veiledWhenTesting("Video playing") }
            if let live { LivePhotoPlayer(photo: live, playing: $livePlaying, loops: true, muted: true).veiledWhenTesting("Live Photo playing") }
        }
        .frame(width: size.width, height: size.height)
        .task {
            guard let asset = model.asset(id) else { return }
            async let moving = asset.mediaSubtypes.contains(.photoLive) ? PhotoLibrary.shared.livePhoto(for: asset, side: 1200) : nil
            for await img in PhotoLibrary.shared.largeImages(for: asset, side: 1200) { image = img }
            live = await moving
            guard asset.mediaType == .video, !Task.isCancelled, let item = await PhotoLibrary.shared.playerItem(for: asset), !Task.isCancelled else { return }
            let p = AVPlayer(playerItem: item)
            p.isMuted = true
            player = p
            p.play()
        }
        .onDisappear { player?.pause() }
    }

    /// As large as fits in 360 x 520, so tall screenshots leave room for the menu.
    private var fitted: CGSize {
        let item = model.item(id)
        let w = CGFloat(max(item?.width ?? 1, 1)), h = CGFloat(max(item?.height ?? 1, 1))
        let scale = min(360 / w, 520 / h)
        return CGSize(width: max(120, w * scale), height: max(120, h * scale))
    }
}

/// Square photo grid, like the Photos app.
struct PhoneGrid: View {
    @Environment(AppModel.self) private var model
    let ids: [String]
    var badge: ((String) -> String?)? = nil
    var onDismiss: ((String) -> Void)? = nil

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 200), spacing: 6)], spacing: 6) {
            ForEach(ids, id: \.self) { id in
                PhoneTile(id: id, list: ids, cornerRadius: 10, badge: badge?(id),
                          onDismiss: onDismiss.map { f in { f(id) } })
            }
        }
        .padding(.horizontal, pageMargin)
    }
}

// MARK: - Full screen

/// Swipe through photos full screen. Videos play; Live Photos play when you press and hold or tap LIVE.
struct PhotoPager: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: ViewerSession
    @State private var page: Int?
    private var index: Int { min(max(page ?? session.start, 0), session.ids.count - 1) }

    init(session: ViewerSession) {
        self.session = session
        _page = State(initialValue: session.start)
    }

    var body: some View {
        let id = session.ids[index]
        let marked = model.isMarked(id)
        NavigationStack {
            GeometryReader { geo in
            // Only builds the pages near the current one, so it opens instantly even from a list of thousands.
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(session.ids.indices, id: \.self) { i in
                        FullPhoto(id: session.ids[i], isCurrent: i == index, topInset: geo.safeAreaInsets.top)
                            .containerRelativeFrame([.horizontal, .vertical])
                            .clipped()
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            .background(.black)
            .ignoresSafeArea()
            }
            .navigationTitle(model.item(id)?.created?.formatted(date: .abbreviated, time: .shortened) ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .bottomBar) {
                    Text(infoLine(id)).font(.caption).foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .padding(.horizontal, 6)
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button(model.item(id)?.isFavorite == true ? "Unfavorite" : "Favorite",
                           systemImage: model.item(id)?.isFavorite == true ? "heart.fill" : "heart") {
                        Task { await model.toggleFavorite(id) }
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button(marked ? "Unmark" : "Mark", systemImage: marked ? "trash.slash" : "trash") { model.toggle(id) }
                        .tint(marked ? .red : nil)
                }
            }
            .sensoryFeedback(.selection, trigger: marked)
        }
        .preferredColorScheme(.dark)
    }

    private func infoLine(_ id: String) -> String {
        var parts: [String] = []
        if let item = model.item(id) { parts.append("\(item.width)×\(item.height)") }
        if let r = model.record(id) {
            let type = Format.fileType(r.uti)
            if !type.isEmpty { parts.append(type) }
            if r.fileSize > 0 { parts.append(Format.bytes(r.fileSize)) }
        }
        parts.append("\(index + 1) of \(session.ids.count)")
        return parts.joined(separator: " · ")
    }
}

struct FullPhoto: View {
    @Environment(AppModel.self) private var model
    let id: String
    let isCurrent: Bool
    /// Height of the title bar, which the page itself extends under.
    var topInset: CGFloat = 0
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var attempt = 0
    @State private var live: PHLivePhoto?
    @State private var livePlaying = false
    @State private var liveWanted = false
    @State private var liveFailed = false

    var body: some View {
        let isLive = model.item(id)?.isLivePhoto == true
        let isVideo = model.item(id)?.isVideo == true
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
                    .blur(radius: PhotoLibrary.hidesPhotos ? 70 : 0)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
                if let live {
                    // Has the usual press-and-hold gesture built in.
                    LivePhotoPlayer(photo: live, playing: $livePlaying)
                        .overlay { if livePlaying { Color.clear.veiledWhenTesting("Live Photo playing") } }
                        .opacity(PhotoLibrary.hidesPhotos && !livePlaying ? 0.02 : 1)
                }
            }
            if failed {
                VStack(spacing: 10) {
                    Label(isVideo ? "This video couldn't be loaded" : "This photo couldn't be loaded", systemImage: "exclamationmark.icloud")
                    Text("It may still be downloading from iCloud.").font(.footnote).foregroundStyle(.secondary)
                    Button("Try Again") { attempt += 1 }.buttonStyle(.glass)
                }
                .padding(20)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            } else if image == nil || (isVideo && player == nil) {
                ProgressView().controlSize(.large)
            }
        }
        .overlay(alignment: .topLeading) {
            if isLive, image != nil {
                LiveBadge(playing: livePlaying, loading: liveWanted, failed: liveFailed) {
                    if livePlaying { livePlaying = false } else if live != nil { livePlaying = true } else { liveFailed = false; liveWanted.toggle() }
                }
                .padding(.leading, 16)
                .padding(.top, topInset + 10)
            }
        }
        // Gets a Live Photo's video ready once you stay on it, or right away when you tap LIVE.
        .task(id: "\(isCurrent)|\(liveWanted)") {
            guard isLive else { return }
            guard isCurrent else { livePlaying = false; return }
            guard live == nil, let asset = model.asset(id) else { return }
            if !liveWanted { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let photo = await PhotoLibrary.shared.livePhoto(for: asset, side: 2400)
            guard !Task.isCancelled else { return }
            live = photo
            if liveWanted { liveWanted = false; livePlaying = photo != nil; liveFailed = photo == nil }
        }
        .task(id: attempt) {
            guard let asset = model.asset(id) else { return }
            for await img in PhotoLibrary.shared.largeImages(for: asset, side: 2400) { image = img }
            if image == nil, !isVideo, !Task.isCancelled { failed = true }
        }
        // Plays while this page is showing, pauses when you swipe away.
        .task(id: "\(isCurrent)|\(attempt)") {
            guard isVideo, isCurrent else { player?.pause(); return }
            failed = false
            if player == nil, let asset = model.asset(id) {
                let item = await PhotoLibrary.shared.playerItem(for: asset)
                guard !Task.isCancelled else { return }
                guard let item else { failed = true; return }
                player = AVPlayer(playerItem: item)
            }
            player?.play()
        }
        .onDisappear { player?.pause() }
    }
}
