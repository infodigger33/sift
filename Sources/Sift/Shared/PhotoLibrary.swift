import AVFoundation
import ImageIO
import Photos
import SwiftUI
#if canImport(AppKit)
import AppKit
/// The image type of the platform: NSImage on the Mac, UIImage on iPhone.
typealias PlatformImage = NSImage
extension NSImage {
    var cgImageValue: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
    static func from(_ image: CGImage) -> NSImage { NSImage(cgImage: image, size: .zero) }
}
extension Image {
    init(platformImage: NSImage) { self.init(nsImage: platformImage) }
}
#else
import UIKit
typealias PlatformImage = UIImage
extension UIImage {
    var cgImageValue: CGImage? { cgImage }
    static func from(_ image: CGImage) -> UIImage { UIImage(cgImage: image) }
}
extension Image {
    init(platformImage: UIImage) { self.init(uiImage: platformImage) }
}
#endif

/// Basic facts about a photo, read from PhotoKit without loading the image.
struct PhotoItem: Identifiable, Hashable, Sendable {
    let id: String
    let created: Date?
    let width: Int
    let height: Int
    var isFavorite: Bool
    let isScreenshotSubtype: Bool
    let hasAdjustments: Bool
    let hasLocation: Bool
    let isLivePhoto: Bool
    let isHidden: Bool
    let burstID: String?
    let isVideo: Bool
    /// Seconds; 0 for photos.
    let duration: Double

    init(asset: PHAsset) {
        id = asset.localIdentifier
        created = asset.creationDate
        width = asset.pixelWidth
        height = asset.pixelHeight
        isFavorite = asset.isFavorite
        isScreenshotSubtype = asset.mediaSubtypes.contains(.photoScreenshot)
        hasAdjustments = asset.hasAdjustments
        hasLocation = asset.location != nil
        isLivePhoto = asset.mediaSubtypes.contains(.photoLive)
        isHidden = asset.isHidden
        burstID = asset.burstIdentifier
        isVideo = asset.mediaType == .video
        duration = asset.mediaType == .video ? asset.duration : 0
    }

    var pixelCount: Int { width * height }
    /// Changes when the photo's content may have changed, so it gets re-analysed.
    var signature: String {
        let base = "\(width)x\(height)|\(hasAdjustments ? 1 : 0)|\(Int(created?.timeIntervalSince1970 ?? 0))"
        return isVideo ? base + "|v\(Int(duration * 10))" : base
    }
}

/// Thread-safe "resume once" guard for PhotoKit callbacks.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

/// Holds a PhotoKit request ID and the continuation's resume, for cancellation from any thread.
private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var id: PHImageRequestID = PHInvalidImageRequestID
    private var resumeFn: ((PlatformImage?, Error?) -> Void)?

    func setResume(_ f: @escaping (PlatformImage?, Error?) -> Void) { lock.lock(); resumeFn = f; lock.unlock() }
    func setID(_ id: PHImageRequestID) { lock.lock(); self.id = id; lock.unlock() }
    func resume(_ image: PlatformImage?, _ error: Error?) { lock.lock(); let f = resumeFn; lock.unlock(); f?(image, error) }
    func cancel(_ manager: PHImageManager) {
        lock.lock(); let id = self.id, f = resumeFn; lock.unlock()
        if id != PHInvalidImageRequestID { manager.cancelImageRequest(id) }
        f?(nil, nil)
    }
}

final class PhotoLibrary: @unchecked Sendable {
    static let shared = PhotoLibrary()
    let imageManager = PHCachingImageManager()
    private let thumbnailCache = NSCache<NSString, PlatformImage>()

    init() {
        thumbnailCache.countLimit = 1500
    }

    // MARK: Access

    var authorization: PHAuthorizationStatus { DemoLibrary.isOn ? .authorized : PHPhotoLibrary.authorizationStatus(for: .readWrite) }

    func requestAuthorization() async -> PHAuthorizationStatus {
        DemoLibrary.isOn ? .authorized : await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    func fetchPhotos(includeHidden: Bool) -> [PHAsset] {
        if DemoLibrary.isOn { return DemoLibrary.assets() }
        let options = PHFetchOptions()
        options.includeHiddenAssets = includeHidden
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var assets: [PHAsset] = []
        for type in [PHAssetMediaType.image, .video] {
            let result = PHAsset.fetchAssets(with: type, options: options)
            assets.reserveCapacity(assets.count + result.count)
            result.enumerateObjects { asset, _, _ in assets.append(asset) }
        }
        return assets
    }

    // MARK: Images

    /// A ~512 px rendition for analysis. Small renditions are usually stored locally even with
    /// "Optimize Mac Storage"; if not, Photos downloads a small version (not the original) when allowed.
    func analysisImage(for asset: PHAsset, side: CGFloat = 512, allowNetwork: Bool, timeout: TimeInterval = 90) async -> CGImage? {
        if DemoLibrary.isOn { return await DemoLibrary.image(asset, side: side) }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = allowNetwork
        options.version = .current
        let (image, error) = await requestImage(asset, side: side, contentMode: .aspectFit, options: options, timeout: timeout)
        if let image { return image.cgImageValue }
        return await Self.isMissingPreview(error) ? imageFromOriginal(asset, side: side, allowNetwork: allowNetwork) : nil
    }

    /// Photos has the item but no preview picture for it, so asking again won't help.
    private static func isMissingPreview(_ error: Error?) -> Bool {
        guard let error = error as NSError? else { return false }
        return error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.missingResource.rawValue
    }

    /// Makes a preview from the original file (the first frame of a video). Used only when Photos has no preview,
    /// because it may download the whole file.
    private func imageFromOriginal(_ asset: PHAsset, side: CGFloat, allowNetwork: Bool) async -> CGImage? {
        let once = Once(), manager = imageManager
        if asset.mediaType == .video {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = allowNetwork
            options.deliveryMode = .automatic
            let video: AVAsset? = await withCheckedContinuation { cont in
                let id = manager.requestAVAsset(forVideo: asset, options: options) { video, _, _ in
                    if once.claim() { cont.resume(returning: video) }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 180) {
                    if once.claim() { manager.cancelImageRequest(id); cont.resume(returning: nil) }
                }
            }
            guard let video else { return nil }
            let generator = AVAssetImageGenerator(asset: video)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: side, height: side)
            return try? await generator.image(at: .zero).image
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        options.version = .current
        let data: Data? = await withCheckedContinuation { cont in
            let id = manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                if once.claim() { cont.resume(returning: data) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 180) {
                if once.claim() { manager.cancelImageRequest(id); cont.resume(returning: nil) }
            }
        }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    /// Grid thumbnail. Cached in memory; cancelled if the tile scrolls away.
    func thumbnail(for asset: PHAsset, pixels: CGFloat) async -> PlatformImage? {
        let bucket: CGFloat = pixels <= 200 ? 200 : pixels <= 400 ? 400 : 700
        let key = "\(asset.localIdentifier)|\(Int(bucket))" as NSString
        if let hit = thumbnailCache.object(forKey: key) { return hit }
        if DemoLibrary.isOn {
            let image = await DemoLibrary.image(asset, side: bucket * 1.4).map(PlatformImage.from)
            if let image { thumbnailCache.setObject(image, forKey: key) }
            return image
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        var (image, error) = await requestImage(asset, side: bucket, contentMode: .aspectFill, options: options, timeout: 60)
        if image == nil, Self.isMissingPreview(error), let cg = await imageFromOriginal(asset, side: bucket, allowNetwork: true) {
            image = PlatformImage.from(cg)
        }
        image = image.map(Self.veil)
        if let image { thumbnailCache.setObject(image, forKey: key) }
        return image
    }

    /// One final (non-degraded) image. The image is nil on failure, timeout or task cancellation.
    private func requestImage(_ asset: PHAsset, side: CGFloat, contentMode: PHImageContentMode,
                              options: PHImageRequestOptions, timeout: TimeInterval) async -> (PlatformImage?, Error?) {
        options.isSynchronous = false
        let once = Once()
        let manager = imageManager
        let box = RequestBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<(PlatformImage?, Error?), Never>) in
                box.setResume { image, error in if once.claim() { cont.resume(returning: (image, error)) } }
                let id = manager.requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                              contentMode: contentMode, options: options) { image, info in
                    if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                    box.resume(image, info?[PHImageErrorKey] as? Error)
                }
                box.setID(id)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { box.cancel(manager) }
                if Task.isCancelled { box.cancel(manager) }
            }
        } onCancel: {
            box.cancel(manager)
        }
    }

    /// Large preview: a quick low-res image first, then the sharp one. Stops when the consuming task is cancelled.
    func largeImages(for asset: PHAsset, side: CGFloat) -> AsyncStream<PlatformImage> {
        AsyncStream { continuation in
            if DemoLibrary.isOn {
                Task {
                    if let cg = await DemoLibrary.image(asset, side: side) { continuation.yield(PlatformImage.from(cg)) }
                    continuation.finish()
                }
                return
            }
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.isNetworkAccessAllowed = true
            options.resizeMode = .exact
            let manager = imageManager
            let id = manager.requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                                          contentMode: .aspectFit, options: options) { image, info in
                if let image { continuation.yield(Self.veil(image)) }
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                guard image == nil, Self.isMissingPreview(info?[PHImageErrorKey] as? Error) else { continuation.finish(); return }
                // Photos has no preview of this one: use the original file.
                Task {
                    if let cg = await self.imageFromOriginal(asset, side: side, allowNetwork: true) { continuation.yield(Self.veil(PlatformImage.from(cg))) }
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in manager.cancelImageRequest(id) }
        }
    }

    /// For troubleshooting: what Photos says about an item, and what happens when asked for its preview.
    func diagnose(_ asset: PHAsset) async -> String {
        var lines = ["\(asset.mediaType == .video ? "Video" : "Photo") \(asset.pixelWidth)x\(asset.pixelHeight), \(asset.duration)s, taken \(asset.creationDate.map(String.init(describing:)) ?? "no date"), hidden \(asset.isHidden), edited \(asset.hasAdjustments), subtypes \(asset.mediaSubtypes.rawValue), source \(asset.sourceType.rawValue)"]
        for r in PHAssetResource.assetResources(for: asset) {
            lines.append("  file: \(r.originalFilename) [\(r.uniformTypeIdentifier)] type \(r.type.rawValue), \(r.value(forKey: "fileSize") ?? "?") bytes, on this Mac: \(r.value(forKey: "locallyAvailable") ?? "?")")
        }
        for (name, mode) in [("sharp", PHImageRequestOptionsDeliveryMode.highQualityFormat), ("quick", .fastFormat)] {
            let options = PHImageRequestOptions()
            options.deliveryMode = mode
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            let once = Once(), started = Date()
            let outcome: String = await withCheckedContinuation { cont in
                imageManager.requestImage(for: asset, targetSize: CGSize(width: 512, height: 512), contentMode: .aspectFit, options: options) { image, info in
                    if mode == .highQualityFormat, (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                    let text = "image \(image.map { "\($0.size)" } ?? "none"), in iCloud \(info?[PHImageResultIsInCloudKey] ?? "-"), error \(info?[PHImageErrorKey] ?? "none")"
                    if once.claim() { cont.resume(returning: text) }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60) { if once.claim() { cont.resume(returning: "no answer in 60 s") } }
            }
            lines.append("  \(name) preview after \(String(format: "%.1f", Date().timeIntervalSince(started)))s: \(outcome)")
        }
        let image = await analysisImage(for: asset, allowNetwork: true)
        lines.append("  Sift can scan it: \(image.map { "yes, \($0.width)x\($0.height)" } ?? "no")")
        return lines.joined(separator: "\n")
    }

    /// For testing the layout without showing anyone's photos: SIFT_HIDE_PHOTOS=1 turns pictures into colour blocks.
    /// Also read-only: nothing is saved, and photos can't be deleted, favorited or put in albums.
    static let hidesPhotos = ProcessInfo.processInfo.environment["SIFT_HIDE_PHOTOS"] != nil

    /// While testing the layout, nothing of yours can be changed.
    static let isReadOnly = hidesPhotos || DemoLibrary.isOn

    private static func veil(_ image: PlatformImage) -> PlatformImage {
        guard hidesPhotos, let cg = image.cgImageValue else { return image }
        let w = 4, h = 4
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage(),
              let big = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        big.interpolationQuality = .none
        big.draw(small, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return big.makeImage().map(PlatformImage.from) ?? image
    }

    /// The moving version of a Live Photo, downloading from iCloud if needed. Nil on failure or cancellation.
    func livePhoto(for asset: PHAsset, side: CGFloat) async -> PHLivePhoto? {
        let options = PHLivePhotoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        let manager = imageManager
        let stream = AsyncStream<PHLivePhoto> { continuation in
            let id = manager.requestLivePhoto(for: asset, targetSize: CGSize(width: side, height: side),
                                              contentMode: .aspectFit, options: options) { photo, info in
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                if let photo { continuation.yield(photo) }
                continuation.finish()
            }
            continuation.onTermination = { _ in manager.cancelImageRequest(id) }
        }
        for await photo in stream { return photo }
        return nil
    }

    // MARK: Metadata

    /// Original filename, type and size of the main resource.
    /// A playable item for a video, downloading from iCloud if needed.
    func playerItem(for asset: PHAsset) async -> AVPlayerItem? {
        if DemoLibrary.isOn { return DemoLibrary.playerItem(asset) }
        return await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .automatic
            imageManager.requestPlayerItem(forVideo: asset, options: options) { item, _ in
                continuation.resume(returning: item)
            }
        }
    }

    static func resourceInfo(for asset: PHAsset) -> (filename: String, uti: String, size: Int64) {
        if DemoLibrary.isOn { return DemoLibrary.info(asset) }
        let resources = PHAssetResource.assetResources(for: asset)
        let main = resources.first { $0.type == .photo || $0.type == .video }
            ?? resources.first { $0.type == .fullSizePhoto || $0.type == .fullSizeVideo } ?? resources.first
        guard let main else { return ("", "", 0) }
        // `fileSize` is not public API but has been readable for years; fall back to 0 if it ever goes away.
        var size: Int64 = 0
        let counted: Set<PHAssetResourceType> = [.photo, .fullSizePhoto, .pairedVideo, .fullSizePairedVideo, .video, .fullSizeVideo]
        for r in resources where counted.contains(r.type) {
            if let n = (r.value(forKey: "fileSize") as? NSNumber)?.int64Value { size += n }
        }
        return (main.filename ?? "", main.uniformTypeIdentifier, size)
    }

    // MARK: Changes

    /// Moves photos to Photos' Recently Deleted. The system shows its own confirmation.
    func delete(_ assets: [PHAsset]) async throws {
        guard !Self.isReadOnly else { throw CocoaError(.userCancelled) }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }
    }

    /// Adds photos to an album (created if needed), for reviewing in Photos instead of deleting here.
    func add(_ assets: [PHAsset], toAlbumNamed name: String) async throws {
        guard !Self.isReadOnly else { throw CocoaError(.userCancelled) }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", name)
        let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
        try await PHPhotoLibrary.shared().performChanges {
            let request: PHAssetCollectionChangeRequest?
            if let existing {
                request = PHAssetCollectionChangeRequest(for: existing)
            } else {
                request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
            }
            request?.addAssets(assets as NSArray)
        }
    }

    func setFavorite(_ asset: PHAsset, _ favorite: Bool) async throws {
        guard !Self.isReadOnly else { throw CocoaError(.userCancelled) }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).isFavorite = favorite
        }
    }
}
