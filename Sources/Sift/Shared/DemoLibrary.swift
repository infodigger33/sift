import AVFoundation
import CoreLocation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// SIFT_DEMO="/folder": runs Sift on the pictures and videos in that folder instead of your Photos library.
/// For checking the layout and making screenshots. Never reads, changes or saves anything of yours.
enum DemoLibrary {
    static let folder = ProcessInfo.processInfo.environment["SIFT_DEMO"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    static let isOn = folder != nil

    static func assets() -> [PHAsset] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder!, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap(DemoAsset.init).sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
    }

    static func image(_ asset: PHAsset, side: CGFloat) async -> CGImage? {
        guard let asset = asset as? DemoAsset else { return nil }
        if asset.mediaType == .video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: asset.url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: side, height: side)
            return try? await generator.image(at: .zero).image
        }
        guard let source = CGImageSourceCreateWithURL(asset.url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    static func playerItem(_ asset: PHAsset) -> AVPlayerItem? { (asset as? DemoAsset).map { AVPlayerItem(url: $0.url) } }

    static func info(_ asset: PHAsset) -> (filename: String, uti: String, size: Int64) {
        guard let asset = asset as? DemoAsset else { return ("", "", 0) }
        let size = (try? asset.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return (asset.url.lastPathComponent, UTType(filenameExtension: asset.url.pathExtension)?.identifier ?? "", Int64(size))
    }
}

/// A file that looks like a photo in the library to the rest of the app.
private final class DemoAsset: PHAsset, @unchecked Sendable {
    let url: URL
    private let size: CGSize, taken: Date?, seconds: Double, place: CLLocation?

    init?(url: URL) {
        self.url = url
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .movie) == true {
            let facts = Self.videoFacts(url)
            size = facts.size; seconds = facts.seconds; place = nil
            taken = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        } else {
            guard type?.conforms(to: .image) == true, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double else { return nil }
            size = CGSize(width: w, height: h); seconds = 0
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy:MM:dd HH:mm:ss"
            taken = ((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(format.date)
            place = p[kCGImagePropertyGPSDictionary] == nil ? nil : CLLocation(latitude: 0, longitude: 0)
        }
        super.init()
    }

    private static func videoFacts(_ url: URL) -> (size: CGSize, seconds: Double) {
        final class Box: @unchecked Sendable { var value = (size: CGSize.zero, seconds: 0.0) }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached {
            let video = AVURLAsset(url: url)
            box.value.seconds = (try? await video.load(.duration).seconds) ?? 0
            box.value.size = (try? await video.loadTracks(withMediaType: .video).first?.load(.naturalSize)) ?? .zero
            done.signal()
        }
        done.wait()
        return box.value
    }

    override func isEqual(_ object: Any?) -> Bool { (object as? DemoAsset)?.url == url }
    override var hash: Int { url.hashValue }
    override var localIdentifier: String { "demo-" + url.lastPathComponent }
    override var creationDate: Date? { taken }
    override var pixelWidth: Int { Int(size.width) }
    override var pixelHeight: Int { Int(size.height) }
    override var mediaType: PHAssetMediaType { seconds > 0 ? .video : .image }
    override var mediaSubtypes: PHAssetMediaSubtype { url.pathExtension == "png" ? .photoScreenshot : [] }
    override var duration: TimeInterval { seconds }
    override var location: CLLocation? { place }
    override var isFavorite: Bool { false }
    override var isHidden: Bool { false }
    override var hasAdjustments: Bool { false }
    override var burstIdentifier: String? { nil }
}
