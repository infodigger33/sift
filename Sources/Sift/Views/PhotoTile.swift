import SwiftUI
import Photos
import SiftCore

/// Which photo the pointer is over, and the large preview if it is open.
@MainActor
@Observable
final class PreviewController {
    var hoveredID: String?
    var hoveredList: [String] = []
    var session: PreviewSession?
    /// Two copies on top of each other.
    var compare: CompareSession?
    /// Shown while the mouse button is held down on a photo.
    var peek: Peek?

    func open(_ id: String, in list: [String]) {
        let ids = list.isEmpty ? [id] : list
        session = PreviewSession(ids: ids, index: ids.firstIndex(of: id) ?? 0)
    }

    func openHovered() {
        guard let id = hoveredID else { return }
        open(id, in: hoveredList)
    }
}

struct PreviewSession: Identifiable {
    let id = UUID()
    var ids: [String]
    var index: Int
}

/// Loads and shows a square PhotoKit thumbnail. With `side == nil` it fills the width it is given.
struct AssetThumbnail: View {
    let asset: PHAsset?
    /// Fixed edge length, or nil to fill the available width.
    var side: CGFloat?
    /// Rough display size, used to pick the image resolution.
    var pixelHint: CGFloat
    /// Width divided by height.
    var aspect: CGFloat = 1
    @State private var image: NSImage?

    var body: some View {
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .frame(width: side, height: side.map { $0 / aspect })
            .overlay {
                ZStack {
                    Rectangle().fill(.quaternary)
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill().accessibilityHidden(true)
                    } else {
                        ProgressView().controlSize(.small).opacity(0.4)
                    }
                }
            }
            .clipped()
            .task(id: "\(asset?.localIdentifier ?? "")|\(Int(pixelHint / 100))") {
                guard let asset else { return }
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                if let img = await PhotoLibrary.shared.thumbnail(for: asset, pixels: pixelHint * scale), !Task.isCancelled {
                    image = img
                }
            }
    }
}

/// One photo. Click toggles "marked for deletion"; holding the button down shows it larger.
struct PhotoTile: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewController.self) private var preview
    let id: String
    let list: [String]
    /// Fixed size (horizontal rows) or nil to fill a grid cell.
    var side: CGFloat? = nil
    var badge: String? = nil
    var isKeeper = false
    var showInfo = true
    var dismissTitle: String? = nil
    var onDismiss: (() -> Void)? = nil
    /// Set inside a duplicate or similar group: shows how this copy compares and lets you pick it as the keeper.
    var cluster: PhotoCluster? = nil
    @State private var hovering = false

    private let radius: CGFloat = 10

    var body: some View {
        let marked = model.isMarked(id)
        let item = model.item(id)
        VStack(alignment: .leading, spacing: 5) {
            AssetThumbnail(asset: model.asset(id), side: side, pixelHint: side ?? CGFloat(model.settings.thumbnailSize) * 1.4)
                .overlay { if marked { Color.red.opacity(0.25) } }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(marked ? Color.red : (isKeeper ? Color.green : Color.primary.opacity(0.08)),
                                      lineWidth: marked || isKeeper ? 3 : 1)
                }
                // Below the buttons, so pressing those never counts as a click on the photo.
                .modifier(HoldToPeek(id: id, label: spoken(item, marked: marked)) { model.toggle(id) })
                .accessibilityAction(named: "Large Preview") { preview.open(id, in: list) }
                .overlay(alignment: .topLeading) {
                    FlowLayout(spacing: 4) {
                        if isKeeper { pill(keeperLabel, systemImage: "star.fill", color: .green) }
                        if let badge { pill(badge, color: .black.opacity(0.55)) }
                        if let item, item.isVideo { pill(Format.clock(item.duration), systemImage: "play.fill", color: .black.opacity(0.55)) }
                        if item?.isLivePhoto == true { pill(nil, systemImage: "livephoto", color: .black.opacity(0.55)) }
                        if item?.isFavorite == true { pill(nil, systemImage: "heart.fill", color: .pink) }
                    }
                    .padding(7)
                    .padding(.trailing, 26)   // room for the mark in the corner
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .topTrailing) {
                    // iOS-style selection circle.
                    ZStack {
                        if marked {
                            Image(systemName: "trash.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .red)
                        } else if hovering {
                            Image(systemName: "circle")
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.5), radius: 2)
                        }
                    }
                    .font(.system(size: 22, weight: .medium))
                    .padding(7)
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .bottomLeading) {
                    if hovering, let cluster, let action = keepAction(cluster) {
                        Button(action: action.run) {
                            // Just the star when the tile is too small for the words.
                            ViewThatFits(in: .horizontal) {
                                Label(action.title, systemImage: action.symbol).fixedSize()
                                Image(systemName: action.symbol)
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).frame(height: 26)
                            .background(.black.opacity(0.6), in: Capsule())
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .padding(7)
                        .padding(.trailing, 32)   // room for the preview button
                        .help(action.help)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if hovering {
                        Button { preview.open(id, in: list) } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .bold))
                                .frame(width: 26, height: 26)
                                .background(.black.opacity(0.55), in: Circle())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .padding(7)
                        .help("Large preview (Space)")
                    }
                }

            if showInfo {
                VStack(alignment: .leading, spacing: 1) {
                    FittingDate(date: item?.created)
                        .font(.caption)
                    Text(infoLine(item))
                        .font(.caption2).foregroundStyle(.secondary)
                        .minimumScaleFactor(0.8)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: side, alignment: .leading)
                .frame(maxWidth: side == nil ? .infinity : nil, alignment: .leading)
            }
            if let cluster {
                CopyTags(facts: model.facts(id, in: cluster))
                .frame(width: side, alignment: .leading)
            }
        }
        .onHover { inside in
            hovering = inside
            if inside { preview.hoveredID = id; preview.hoveredList = list }
            else if preview.hoveredID == id { preview.hoveredID = nil }
        }
        .contextMenu {
            Button(marked ? "Unmark" : "Mark for Deletion") { model.toggle(id) }
            Button("Large Preview") { preview.open(id, in: list) }
            Button(item?.isFavorite == true ? "Remove from Favorites" : "Add to Favorites") {
                Task { await model.toggleFavorite(id) }
            }
            if let cluster {
                Button("Compare") { preview.compare = CompareSession(cluster, with: id, model: model) }
                Divider()
                if let action = keepAction(cluster) { Button(action.title, action: action.run) }
                if cluster.kind == .similar { Button("Keep Only This One") { model.setKeeper(id, in: cluster) } }
                if model.isKeeperOverridden(cluster) {
                    Button("Go Back to Sift's Suggestion") { model.resetKeeper(in: cluster) }
                }
            }
            if let dismissTitle, let onDismiss {
                Divider()
                Button(dismissTitle, action: onDismiss)
            }
        }
    }

    /// "Best" for the top pick, "Keep" for further ones in a series.
    private var keeperLabel: String {
        guard let cluster, cluster.kind == .similar, model.keepers(in: cluster).first != id else { return "Best" }
        return "Keep"
    }

    /// Copies: keep this one instead. Series: add this one to, or take it off, the ones to keep.
    private func keepAction(_ cluster: PhotoCluster) -> (title: String, symbol: String, help: String, run: () -> Void)? {
        if cluster.kind == .duplicate {
            return isKeeper ? nil : ("Keep This", "star", "Keep this copy instead of the one Sift suggested", { model.setKeeper(id, in: cluster) })
        }
        if !isKeeper { return ("Keep Too", "star", "Keep this photo as well", { model.toggleKeeper(id, in: cluster) }) }
        guard model.keepers(in: cluster).count > 1 else { return nil }
        return ("Don't Keep", "star.slash", "Take this photo off the ones to keep", { model.toggleKeeper(id, in: cluster) })
    }

    private func spoken(_ item: PhotoItem?, marked: Bool) -> String {
        [item?.isVideo == true ? "Video" : "Photo", item?.created.map { Format.date.string(from: $0) },
         isKeeper ? keeperLabel : nil, marked ? "Marked for deletion" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func infoLine(_ item: PhotoItem?) -> String {
        var parts: [String] = []
        if let item { parts.append("\(item.width)×\(item.height)") }
        if let size = model.record(id)?.fileSize, size > 0 { parts.append(Format.bytes(size)) }
        return parts.joined(separator: " · ")
    }

    private func pill(_ text: String?, systemImage: String? = nil, color: Color) -> some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage) }
            if let text { Text(text) }
        }
        .lineLimit(1)
        .font(.caption2.bold())
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(color, in: Capsule())
        .foregroundStyle(.white)
    }
}

/// Photo grid whose columns fill the full width, left edge aligned with the headers above it.
struct PhotoGrid: View {
    @Environment(AppModel.self) private var model
    let ids: [String]
    var badge: ((String) -> String?)? = nil
    var dismissTitle: String? = nil
    var onDismiss: ((String) -> Void)? = nil

    var body: some View {
        let side = CGFloat(model.settings.thumbnailSize)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: side, maximum: side * 1.5), spacing: Layout.gridSpacing, alignment: .top)],
                  alignment: .leading, spacing: 16) {
            ForEach(ids, id: \.self) { id in
                PhotoTile(id: id, list: ids, badge: badge?(id), dismissTitle: dismissTitle,
                          onDismiss: onDismiss.map { f in { f(id) } })
            }
        }
    }
}

/// Space opens the preview of the photo under the pointer.
struct SpacePreviewModifier: ViewModifier {
    @Environment(PreviewController.self) private var preview
    func body(content: Content) -> some View {
        content.background {
            Button("Preview") { preview.openHovered() }
                .keyboardShortcut(.space, modifiers: [])
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func spaceToPreview() -> some View { modifier(SpacePreviewModifier()) }
}
