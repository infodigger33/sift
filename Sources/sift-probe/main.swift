// sift-probe: run Sift's analysis on image files (no Photos library access).
//
//   sift-probe analyze <folder>           metrics, junk scores and groups for every image in a folder
//   sift-probe variants <image> <outdir>  write blurred/dark/re-encoded test variants of an image
import Foundation
import CoreGraphics
import ImageIO
import CoreImage
import UniformTypeIdentifiers
import SiftCore

func loadImage(_ url: URL, maxPixel: Int = ImageAnalyzer.workingSize) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                 kCGImageSourceCreateThumbnailWithTransform: true,
                                 kCGImageSourceThumbnailMaxPixelSize: maxPixel]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
}

func pixelSize(_ url: URL) -> (Int, Int) {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return (0, 0) }
    return (p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0)
}

func analyze(folder: String) {
    let dir = URL(fileURLWithPath: folder)
    let exts: Set<String> = ["jpg", "jpeg", "png", "heic", "tif", "tiff"]
    let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
        .filter { exts.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    var items: [GroupingItem] = []
    var prints: [(String, [Float])] = []
    print(String(format: "%-34@ %5@ %5@ %5@ %7@ %6@ %6@ | %5@ %5@ %5@ %5@ %@", "file" as NSString, "mean", "std", "p95", "sharp", "edges", "aesth",
                 "dark", "blank", "blur", "lowQ", "→ class @0.4"))
    for url in files {
        guard let image = loadImage(url), let a = ImageAnalyzer.analyze(image) else { print("could not read \(url.lastPathComponent)"); continue }
        let m = a.metrics
        let s = JunkClassifier.scores(m, aesthetics: a.aesthetics)
        let kind = JunkClassifier.classify(s) { _ in 0.4 }
        print(String(format: "%-34@ %5.2f %5.3f %5.2f %7.1f %6.3f %6.2f | %5.2f %5.2f %5.2f %5.2f %@%@",
                     url.lastPathComponent as NSString, m.meanLuma, m.lumaStdDev, m.p95Luma, m.sharpness, m.edgeDensity,
                     a.aesthetics ?? .nan, s.dark, s.blank, s.blurry, s.lowQuality,
                     (kind?.rawValue ?? "-") as NSString, (a.isUtility == true ? " (utility)" : "") as NSString))
        let (w, h) = pixelSize(url)
        items.append(GroupingItem(id: url.lastPathComponent, created: nil, width: w, height: h, pHash: m.pHash, dHash: m.dHash,
                                  featurePrint: a.featurePrint, thumbnail: a.thumbnail,
                                  meanLuma: m.meanLuma, sharpness: m.sharpness, isScreenshot: url.lastPathComponent.lowercased().contains("screenshot")))
        if let fp = a.featurePrint { prints.append((url.lastPathComponent, fp)) }
    }
    print("\nFeature-print distance / pHash distance between pairs:")
    for i in 0..<items.count {
        for j in (i + 1)..<items.count {
            guard let a = items[i].featurePrint, let b = items[j].featurePrint else { continue }
            print(String(format: "  %5.3f  px %5.2f  ph %2d  dh %2d   %@  ~  %@", ImageAnalyzer.distance(a, b),
                         Thumbnail.difference(items[i].thumbnail!, items[j].thumbnail!),
                         Hash64.distance(items[i].pHash, items[j].pHash), Hash64.distance(items[i].dHash, items[j].dHash),
                         items[i].id as NSString, items[j].id as NSString))
        }
    }
    let (dups, _) = Grouper.cluster(items)
    print("\nDuplicate groups:")
    for g in dups { print("  [spread \(String(format: "%.3f", g.spread))] " + g.memberIDs.joined(separator: ", ")) }
}

func write(_ image: CIImage, to url: URL, context: CIContext, quality: Double = 0.9) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    try? context.writeJPEGRepresentation(of: image, to: url, colorSpace: cs,
                                         options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality])
}

func variants(source: String, out: String) {
    let url = URL(fileURLWithPath: source), dir = URL(fileURLWithPath: out)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    guard let base = CIImage(contentsOf: url) else { print("cannot read \(source)"); return }
    let ctx = CIContext(), stem = url.deletingPathExtension().lastPathComponent, extent = base.extent
    func name(_ s: String) -> URL { dir.appendingPathComponent("\(stem)-\(s).jpg") }
    write(base, to: name("original"), context: ctx, quality: 0.95)
    // Re-encoded smaller copy, like a Google Photos "storage saver" download.
    let small = base.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
    write(small, to: name("reencoded"), context: ctx, quality: 0.55)
    // Slightly cropped and brightened copy (an edit) - similar, not identical.
    let crop = base.cropped(to: extent.insetBy(dx: extent.width * 0.04, dy: extent.height * 0.04))
        .applyingFilter("CIExposureAdjust", parameters: ["inputEV": 0.4])
    write(crop, to: name("edited"), context: ctx)
    for r in [3.0, 8.0, 20.0] {
        let blurred = base.clampedToExtent().applyingGaussianBlur(sigma: r * extent.width / 1500).cropped(to: extent)
        write(blurred, to: name("blur\(Int(r))"), context: ctx)
    }
    // Motion blur (camera shake).
    let shake = base.clampedToExtent().applyingFilter("CIMotionBlur", parameters: ["inputRadius": 25 * extent.width / 1500, "inputAngle": 0.3]).cropped(to: extent)
    write(shake, to: name("shake"), context: ctx)
    for ev in [-3.0, -6.0] {
        write(base.applyingFilter("CIExposureAdjust", parameters: ["inputEV": ev]), to: name("dark\(Int(-ev))"), context: ctx)
    }
    write(base.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 3.5]), to: name("washed"), context: ctx)
    // Pocket shot: near-black with sensor noise.
    let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!.cropped(to: extent)
        .applyingFilter("CIColorControls", parameters: ["inputSaturation": 0, "inputBrightness": -0.93, "inputContrast": 0.3])
    write(noise, to: name("pocket"), context: ctx)
    // Featureless wall.
    let wall = CIImage(color: CIColor(red: 0.78, green: 0.74, blue: 0.68)).cropped(to: extent)
        .applyingFilter("CIVignette", parameters: ["inputIntensity": 0.6, "inputRadius": 2])
    write(wall, to: name("wall"), context: ctx)
    print("wrote variants of \(stem) to \(out)")
}

import SQLite3

/// Reads Sift's analysis cache and prints how candidate duplicate pairs separate.
/// Pairs are labelled by filename: same name stem = probably the same picture; consecutive numbers = different frames.
func pairs(db path: String) {
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { print("cannot open"); return }
    var stmt: OpaquePointer?
    sqlite3_prepare_v2(db, "SELECT filename, size, metrics, thumb, fp FROM analysis", -1, &stmt, nil)
    struct Row { var name: String; var size: Int64; var ph: UInt64; var luma: Float; var sharp: Float; var thumb: [UInt8]; var fp: [Float] }
    var rows: [Row] = []
    func blob(_ i: Int32) -> [UInt8] {
        let n = Int(sqlite3_column_bytes(stmt, i)); guard n > 0, let p = sqlite3_column_blob(stmt, i) else { return [] }
        return [UInt8](UnsafeRawBufferPointer(start: p, count: n))
    }
    while sqlite3_step(stmt) == SQLITE_ROW {
        let name = String(cString: sqlite3_column_text(stmt, 0))
        let m = blob(2), t = blob(3), f = blob(4)
        guard m.count == 48, t.count == 1024, !f.isEmpty else { continue }
        func u32(_ o: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(m[o + $1]) << (8 * UInt32($1)) } }
        let ph = (0..<8).reduce(UInt64(0)) { $0 | UInt64(m[32 + $1]) << (8 * UInt64($1)) }
        let fp = f.withUnsafeBytes { $0.bindMemory(to: Float16.self).map { Float($0) } }
        rows.append(Row(name: name, size: sqlite3_column_int64(stmt, 1), ph: ph, luma: Float(bitPattern: u32(0)),
                        sharp: Float(bitPattern: u32(20)), thumb: t, fp: fp))
    }
    print("\(rows.count) rows")
    var tree = HashTree()
    for (i, r) in rows.enumerated() { tree.insert(r.ph, item: i) }
    func parse(_ n: String) -> (stem: String, num: Int?) {
        let stem = (n as NSString).deletingPathExtension.uppercased()
        let digits = stem.reversed().prefix { $0.isNumber }
        return (stem, Int(String(digits.reversed())))
    }
    if CommandLine.arguments.contains("--bench") {
        // Synthetic capture times (one photo every 20 s, bursts every 50) to exercise the time-based passes.
        let items = rows.enumerated().map { i, r in
            GroupingItem(id: "\(i)", created: Date(timeIntervalSince1970: 1_500_000_000 + Double(i * 20 - (i % 50 == 0 ? 15 : 0))),
                         width: 4032, height: 3024, pHash: r.ph, dHash: 0, featurePrint: r.fp, thumbnail: r.thumb,
                         meanLuma: r.luma, sharpness: r.sharp, isScreenshot: r.name.uppercased().hasSuffix(".PNG"))
        }
        let start = Date()
        var marks: [(Double, Double)] = []
        let result = Grouper.cluster(items) { p in marks.append((p, Date().timeIntervalSince(start))) }
        print(String(format: "cluster: %.1f s, %d duplicate groups, %d similar groups", Date().timeIntervalSince(start), result.duplicates.count, result.similar.count))
        var last = -1.0
        for (p, t) in marks where p - last >= 0.1 || p == 1 { print(String(format: "  progress %.2f at %.1f s", p, t)); last = p }
        return
    }
    var out: [String] = []
    for i in 0..<rows.count {
        for j in tree.query(rows[i].ph, radius: 10) where j > i {
            let a = rows[i], b = rows[j]
            guard abs(a.luma - b.luma) <= 0.08 else { continue }
            let mad = Thumbnail.difference(a.thumb, b.thumb)
            guard mad <= 10 else { continue }
            let d = ImageAnalyzer.distance(a.fp, b.fp)
            let pa = parse(a.name), pb = parse(b.name)
            var label = "other"
            if pa.stem == pb.stem { label = "SAME" }
            else if let x = pa.num, let y = pb.num, abs(x - y) <= 3, pa.stem.prefix(3) == pb.stem.prefix(3) { label = "SEQ" }
            let sizeRatio = Double(max(a.size, b.size)) / Double(max(1, min(a.size, b.size)))
            out.append(String(format: "%@ mad %5.2f fp %5.3f ph %2d sizeX %4.1f  %@ | %@", label, mad, d, Hash64.distance(a.ph, b.ph), sizeRatio, a.name, b.name))
        }
    }
    for line in out { print(line) }
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "analyze" where args.count == 3: analyze(folder: args[2])
case "variants" where args.count == 4: variants(source: args[2], out: args[3])
case "pairs" where args.count >= 3: pairs(db: args[2])
default:
    print("usage: sift-probe analyze <folder> | sift-probe variants <image> <outdir>")
    exit(2)
}
