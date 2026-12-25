import Foundation
import CoreGraphics
import Vision

/// One face in a photo.
public struct FaceInfo: Codable, Sendable, Equatable {
    /// Share of the photo the face covers, 0 ... 1.
    public var area: Float
    /// Apple's face capture quality, 0 ... 1: sharpness, light, pose and expression together.
    public var quality: Float
    /// How open the eyes are: eye height over width, averaged. About 0.1 closed, 0.3 open. nil when not visible.
    public var eyeOpenness: Float?
    /// Fine detail inside the face.
    public var sharpness: Float
    public init(area: Float, quality: Float, eyeOpenness: Float?, sharpness: Float) {
        self.area = area; self.quality = quality; self.eyeOpenness = eyeOpenness; self.sharpness = sharpness
    }
}

/// What makes one shot in a series better than the next. Measured on a larger rendition than the scan uses.
public struct ShotQuality: Codable, Sendable, Equatable {
    public var faces: [FaceInfo]
    /// Fine detail in the sharpest parts of the photo.
    public var sharpness: Float
    /// How clearly the photo shows someone or something, 0 ... 1. Only measured for suspicious photos.
    public var subject: Float?
    public init(faces: [FaceInfo], sharpness: Float, subject: Float? = nil) { self.faces = faces; self.sharpness = sharpness; self.subject = subject }
}

public enum ShotAnalyzer {
    public static let side = 1024

    public static func analyze(_ image: CGImage, findSubject: Bool = false) -> ShotQuality? {
        let scale = min(1, Double(side) / Double(max(image.width, image.height, 1)))
        let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
        guard w >= 32, h >= 32, let gray = ImageAnalyzer.grayscale(image, width: w, height: h, quality: .medium) else { return nil }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let landmarks = VNDetectFaceLandmarksRequest()
        try? handler.perform([landmarks])
        let found = landmarks.results ?? []
        var qualities: [UUID: Float] = [:]
        if !found.isEmpty {
            let request = VNDetectFaceCaptureQualityRequest()
            request.inputFaceObservations = found
            try? handler.perform([request])
            // Results come back in input order.
            for (face, rated) in zip(found, request.results ?? []) { qualities[face.uuid] = rated.faceCaptureQuality }
        }
        let faces = found.compactMap { face -> FaceInfo? in
            let box = face.boundingBox
            guard box.width > 0.02, face.confidence > 0.4 else { return nil }
            // Vision's origin is bottom left; the pixel buffer starts at the top.
            let x0 = max(1, Int(box.minX * Double(w))), x1 = min(w - 1, Int(box.maxX * Double(w)))
            let y0 = max(1, Int((1 - box.maxY) * Double(h))), y1 = min(h - 1, Int((1 - box.minY) * Double(h)))
            let eyes = [face.landmarks?.leftEye, face.landmarks?.rightEye].compactMap { $0 }.compactMap { openness($0, imageSize: CGSize(width: w, height: h)) }
            return FaceInfo(area: Float(box.width * box.height), quality: qualities[face.uuid] ?? 0,
                            eyeOpenness: eyes.isEmpty ? nil : eyes.reduce(0, +) / Float(eyes.count),
                            sharpness: detail(gray, width: w, x0..<max(x0, x1), y0..<max(y0, y1)))
        }
        .sorted { $0.area > $1.area }

        // 12 x 12 tiles; the average of the sharpest 8 ignores backgrounds that are meant to be soft.
        let grid = 12
        var tiles: [Float] = []
        for ty in 0..<grid {
            for tx in 0..<grid {
                tiles.append(detail(gray, width: w, max(1, tx * w / grid)..<min(w - 1, (tx + 1) * w / grid),
                                    max(1, ty * h / grid)..<min(h - 1, (ty + 1) * h / grid)))
            }
        }
        let top = tiles.sorted(by: >).prefix(8)
        return ShotQuality(faces: Array(faces.prefix(12)), sharpness: top.reduce(0, +) / Float(max(1, top.count)),
                           subject: findSubject ? subject(handler, faces: faces) : nil)
    }

    /// People, pets, or anything that stands out from its background.
    static func subject(_ handler: VNImageRequestHandler, faces: [FaceInfo]) -> Float {
        let people = VNDetectHumanRectanglesRequest(), animals = VNRecognizeAnimalsRequest()
        let objects = VNGenerateObjectnessBasedSaliencyImageRequest()
        people.upperBodyOnly = false
        for request in [people, animals, objects] as [VNRequest] { try? handler.perform([request]) }
        func strongest(_ found: [VNRecognizedObjectObservation]?) -> Float { found?.filter { $0.boundingBox.width * $0.boundingBox.height > 0.01 }.map(\.confidence).max() ?? 0 }
        let person = people.results?.filter { $0.boundingBox.width * $0.boundingBox.height > 0.03 }.map(\.confidence).max() ?? 0
        // An object only counts for part: a floor lamp in a pocket shot isn't a reason to keep it.
        let thing = (objects.results?.first?.salientObjects?.map(\.confidence).max() ?? 0) * 0.35
        return max(faces.isEmpty ? 0 : 1, person, strongest(animals.results), thing)
    }

    /// Eye height over width, measured along the eye's own axis so a tilted head doesn't matter.
    static func openness(_ eye: VNFaceLandmarkRegion2D, imageSize: CGSize) -> Float? {
        let p = eye.pointsInImage(imageSize: imageSize)
        guard p.count >= 4 else { return nil }
        // The two points furthest apart are the corners.
        var a = p[0], b = p[1], longest = 0.0
        for i in 0..<p.count { for j in (i + 1)..<p.count {
            let d = hypot(p[i].x - p[j].x, p[i].y - p[j].y)
            if d > longest { longest = d; a = p[i]; b = p[j] }
        } }
        guard longest > 4 else { return nil }
        let nx = -(b.y - a.y) / longest, ny = (b.x - a.x) / longest
        let offsets = p.map { ($0.x - a.x) * nx + ($0.y - a.y) * ny }
        return Float((offsets.max()! - offsets.min()!) / longest)
    }

    /// Variance of the Laplacian in part of a grayscale picture.
    static func detail(_ gray: [UInt8], width w: Int, _ xs: Range<Int>, _ ys: Range<Int>) -> Float {
        guard xs.count > 2, ys.count > 2 else { return 0 }
        var sum = 0.0, squares = 0.0, n = 0.0
        gray.withUnsafeBufferPointer { p in
            for y in ys {
                for x in xs {
                    let i = y * w + x
                    let l = Double(4 * Int(p[i]) - Int(p[i - 1]) - Int(p[i + 1]) - Int(p[i - w]) - Int(p[i + w]))
                    sum += l; squares += l * l; n += 1
                }
            }
        }
        return Float(max(0, squares / n - (sum / n) * (sum / n)))
    }
}
