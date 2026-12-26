import AppKit
import AVFoundation
import CoreImage
import Photos
import SiftCore

/// Read-only measurements on the real library, for tuning limits. Never changes photos, marks or results.
@MainActor
enum DeveloperTools {
    struct Request: Codable {
        /// [first ID, second ID, quarter turns]
        var pairs: [[String]] = []
        var shots: [String] = []
        /// Each list becomes one numbered contact sheet.
        var sheets: [[String]] = []
        var sheetFolder: String?
        var videos: [String] = []
        /// Photos to measure as they are and with known blur added.
        var blur: [String]? = nil
        /// Photos to time each scanning step on.
        var timing: [String]? = nil
        /// Run a normal scan and report how long each step took and what was found.
        var scan: Bool? = nil
        /// Items to open the way the large preview does: load the picture, or play the video without sound.
        var previews: [String]? = nil
        /// Check that every item can be found again by its iCloud name, and the members of hidden groups in particular.
        var names: Bool? = nil
    }
    struct Answer: Codable {
        var pairs: [PairDifference?] = []
        var shots: [String: ShotQuality] = [:]
        var videos: [String: String] = [:]
        var seconds: [String: Double] = [:]
        var blur: [String: [BlurMeasure]] = [:]
        var rates: [String: Double] = [:]
        var previews: [String: String] = [:]
        var names: [String: Int] = [:]
    }

    /// Opens one item like PhotoViewer does and says how that went.
    private static func preview(_ model: AppModel, _ id: String) async -> String {
        guard let asset = model.asset(id) else { return "gone" }
        let started = Date()
        func time() -> String { String(format: "%.1f", Date().timeIntervalSince(started)) }
        guard asset.mediaType == .video else {
            var first: String?, size = ""
            let load = Task { @MainActor in
                for await image in PhotoLibrary.shared.largeImages(for: asset, side: 2400) {
                    if first == nil { first = time() }
                    size = "\(Int(image.size.width))x\(Int(image.size.height))"
                }
            }
            let limit = Task { try await Task.sleep(for: .seconds(25)); load.cancel() }
            await load.value
            limit.cancel()
            return first.map { "photo ok first \($0) last \(time()) \(size)" } ?? "photo FAILED after \(time())"
        }
        guard let item = await PhotoLibrary.shared.playerItem(for: asset) else { return "video FAILED no item after \(time())" }
        let player = AVPlayer(playerItem: item), ready = time()
        player.isMuted = true
        player.play()
        while Date().timeIntervalSince(started) < 25 {
            if item.status == .failed { return "video FAILED \(item.error?.localizedDescription ?? "?")" }
            if player.currentTime().seconds > min(0.4, asset.duration / 2) {
                player.pause()
                return "video ok ready \(ready) playing \(time())"
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        player.pause()
        return "video FAILED not playing after \(time()), \(Int(asset.duration))s long"
    }

    /// Run with the environment variable SIFT_MEASURE="request.json|answer.json".
    static func measure(_ model: AppModel, input: String, output: String) async {
        guard let data = FileManager.default.contents(atPath: input), let request = try? JSONDecoder().decode(Request.self, from: data) else {
            print("Couldn't read the request"); return
        }
        var answer = Answer(), clock = Date()
        func lap(_ name: String) { answer.seconds[name] = Date().timeIntervalSince(clock); clock = Date() }

        answer.pairs = await concurrent(request.pairs) { pair -> PairDifference? in
            guard let a = await model.asset(pair[0]), let b = await model.asset(pair[1]) else { return nil }
            async let ia = PhotoLibrary.shared.analysisImage(for: a, side: 1024, allowNetwork: true, timeout: 40)
            async let ib = PhotoLibrary.shared.analysisImage(for: b, side: 1024, allowNetwork: true, timeout: 40)
            guard let x = await ia, let y = await ib else { return nil }
            return PairCheck.compare(x, y, quarterTurns: pair.count > 2 ? Int(pair[2]) ?? 0 : 0)
        }
        lap("pairs")
        if request.names == true {
            let ids = Array(model.items.keys), hidden = Set(model.dismissedClusters.compactMap(GroupKey.init(clusterID:)).flatMap(\.members))
            answer.names = await Task.detached {
                let names = PhotoLibrary.cloudNames(for: ids), found = PhotoLibrary.photos(named: Array(names.values))
                func same(_ id: String) -> Bool { names[id].flatMap { found[$0] } == id }
                return ["items": ids.count, "named": names.count, "different names": Set(names.values).count, "found": found.count,
                        "same photo": ids.count(where: same), "wrong photo": ids.count { id in names[id].flatMap { found[$0] }.map { $0 != id } ?? false },
                        "in hidden groups": hidden.count, "of those the same photo": hidden.count(where: same)]
            }.value
            lap("names")
        }
        let shots = await concurrent(request.shots) { id -> ShotQuality? in
            guard let a = await model.asset(id),
                  let image = await PhotoLibrary.shared.analysisImage(for: a, side: 1024, allowNetwork: true, timeout: 40) else { return nil }
            return ShotAnalyzer.analyze(image)
        }
        for (id, q) in zip(request.shots, shots) { if let q { answer.shots[id] = q } }
        lap("shots")
        if let folder = request.sheetFolder {
            for (i, ids) in request.sheets.enumerated() { await sheet(model, ids, to: "\(folder)/sheet-\(i).jpg") }
        }
        lap("sheets")
        let opened = await concurrent(request.previews ?? [], width: 4) { id in await preview(model, id) }
        for (id, text) in zip(request.previews ?? [], opened) { answer.previews[id] = text }
        lap("previews")
        for id in request.videos {
            guard let asset = model.asset(id) else { continue }
            let started = Date()
            let item = await PhotoLibrary.shared.playerItem(for: asset)
            var text = "\(asset.duration)s \(item.map { String(describing: type(of: $0.asset)) } ?? "no item")"
            if let video = item?.asset {
                let generator = AVAssetImageGenerator(asset: video)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 512, height: 512)
                do {
                    let frame = try await generator.image(at: CMTime(seconds: asset.duration / 2, preferredTimescale: 600)).image
                    text += " frame \(frame.width)x\(frame.height)"
                } catch { text += " no frame: \(error.localizedDescription)" }
            }
            answer.videos[id] = text + String(format: " after %.1fs", Date().timeIntervalSince(started))
        }
        lap("videos")
        if request.scan == true {
            model.scan()
            var step = "", since = Date()
            while model.isScanning {
                let now = model.phase == .analyzing ? model.progress.step : "\(model.phase)"
                if now != step { print(String(format: "%6.1fs  %@", Date().timeIntervalSince(since), step)); step = now; since = Date() }
                try? await Task.sleep(for: .milliseconds(50))
            }
            print(String(format: "%6.1fs  %@", Date().timeIntervalSince(since), step), model.toast?.message ?? "")
            let sizes = model.similar.map { model.keepers(in: $0).count }
            print("duplicates \(model.duplicates.count) videos \(model.videoDuplicates.count) series \(model.similar.count) photos in series \(model.similar.flatMap(\.memberIDs).count) with several picks \(sizes.filter { $0 > 1 }.count) most \(sizes.max() ?? 0)")
            // How often a pick is worse than a shot it was chosen over.
            var blurryPick = 0, blinkPick = 0
            for c in model.similar {
                guard let id = model.keepers(in: c).first, model.item(id)?.isFavorite != true, model.item(id)?.hasAdjustments != true else { continue }
                let smear = c.memberIDs.compactMap { model.record($0)?.blur?.smear }
                if let mine = model.record(id)?.blur?.smear, mine >= 0.45, (smear.min() ?? 1) < 0.35 { blurryPick += 1 }
                if model.facts(id, in: c).contains(where: { $0.text == "Eyes closed" }) { blinkPick += 1 }
            }
            print("picks that are blurry although a sharp shot exists \(blurryPick), with closed eyes although open ones exist \(blinkPick)")
            print("lists", model.junk.map { "\($0.key.rawValue) \($0.value.count)" }.sorted(), "screenshots", model.screenshots.count)
            print("reasons", Dictionary(grouping: model.similar.compactMap { model.picks[$0.id]?.first?.reason }) { $0 }.mapValues(\.count))
        }
        let blurs = await concurrent(request.blur ?? []) { id -> [BlurMeasure]? in
            guard let a = await model.asset(id),
                  let image = await PhotoLibrary.shared.analysisImage(for: a, allowNetwork: false, timeout: 20) else { return nil }
            let versions = [image, blurred(image, motion: 7), blurred(image, motion: 15), blurred(image, motion: 30), blurred(image, gaussian: 1.5), blurred(image, gaussian: 4)]
            return versions.compactMap { $0.flatMap(BlurEstimator.measure) }
        }
        for (id, b) in zip(request.blur ?? [], blurs) { if let b { answer.blur[id] = b } }
        lap("blur")
        if let ids = request.timing, !ids.isEmpty {
            for width in [6, 12, 24] {
                let t = Date()
                let images = await concurrent(ids, width: width) { id -> CGImage? in
                    guard let a = await model.asset(id) else { return nil }
                    return await PhotoLibrary.shared.analysisImage(for: a, allowNetwork: false, timeout: 20)
                }
                answer.rates["fetch, \(width) at once"] = Double(ids.count) / Date().timeIntervalSince(t)
                guard width == 6 else { continue }
                let found = images.compactMap { $0 }
                answer.rates["found"] = Double(found.count)
                for (name, work) in [("pixels", { _ = ImageAnalyzer.measure($0) }), ("vision", { _ = ImageAnalyzer.vision(for: $0) }),
                                     ("blur", { _ = BlurEstimator.measure($0) }), ("shot quality", { _ = ShotAnalyzer.analyze($0) })] as [(String, @Sendable (CGImage) -> Void)] {
                    let t = Date()
                    _ = await concurrent(found, width: 6) { image -> Bool? in work(image); return true }
                    answer.rates[name] = Double(found.count) / Date().timeIntervalSince(t)
                }
            }
            for (name, skip, files) in [("before 1", false, true), ("now 1", true, true), ("before 2", false, true), ("now 2", true, true), ("before 3", false, true), ("now 3", true, true)] {
                let t = Date(), gate = Gate(4)
                var plainCount = 0
                for id in ids { if let a = model.asset(id), a.mediaType == .video || a.mediaSubtypes.contains(.photoScreenshot) { plainCount += 1 } }
                answer.rates["without rating"] = Double(plainCount)
                _ = await concurrent(ids, width: 18) { id -> Bool? in
                    guard let a = await model.asset(id), let image = await PhotoLibrary.shared.analysisImage(for: a, allowNetwork: false, timeout: 20) else { return nil }
                    let plain = a.mediaType == .video || a.mediaSubtypes.contains(.photoScreenshot)
                    _ = await gate.run { ImageAnalyzer.analyze(image, rate: !skip || !plain) }
                    if files { _ = PhotoLibrary.resourceInfo(for: a) }
                    return true
                }
                answer.rates["scan: " + name] = Double(ids.count) / Date().timeIntervalSince(t)
            }
            let t = Date()
            _ = await concurrent(ids, width: 6) { id -> Bool? in
                guard let a = await model.asset(id) else { return nil }
                _ = PhotoLibrary.resourceInfo(for: a); return true
            }
            answer.rates["file details"] = Double(ids.count) / Date().timeIntervalSince(t)
        }
        lap("timing")
        try? JSONEncoder().encode(answer).write(to: URL(fileURLWithPath: output))
        print("Done", answer.seconds)
    }

    private static func concurrent<T: Sendable, R: Sendable>(_ list: [T], width: Int = 8, _ work: @escaping @Sendable (T) async -> R?) async -> [R?] {
        var out = [R?](repeating: nil, count: list.count)
        await withTaskGroup(of: (Int, R?).self) { group in
            var next = 0
            func add() { guard next < list.count else { return }; let i = next, x = list[i]; next += 1; group.addTask { (i, await work(x)) } }
            for _ in 0..<width { add() }
            for await (i, r) in group { out[i] = r; add() }
        }
        return out
    }

    nonisolated private static func blurred(_ image: CGImage, motion: Double? = nil, gaussian: Double? = nil) -> CGImage? {
        let input = CIImage(cgImage: image)
        let filter = motion != nil ? CIFilter(name: "CIMotionBlur", parameters: ["inputRadius": motion! / 2, "inputAngle": 0.6]) : CIFilter(name: "CIGaussianBlur", parameters: ["inputRadius": gaussian!])
        filter?.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        return filter?.outputImage.flatMap { context.createCGImage($0, from: input.extent) }
    }
    nonisolated private static let context = CIContext()

    private static func sheet(_ model: AppModel, _ ids: [String], to path: String) async {
        let side = 240, columns = min(6, max(1, ids.count)), rows = (ids.count + columns - 1) / columns
        guard let ctx = CGContext(data: nil, width: columns * side, height: rows * side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        for (i, id) in ids.enumerated() {
            guard let asset = model.asset(id), let image = await PhotoLibrary.shared.analysisImage(for: asset, allowNetwork: true, timeout: 30) else { continue }
            let scale = Double(side - 4) / Double(max(image.width, image.height))
            let w = Double(image.width) * scale, h = Double(image.height) * scale
            let x = Double(i % columns * side) + (Double(side) - w) / 2, y = Double((rows - 1 - i / columns) * side) + (Double(side) - h) / 2
            ctx.draw(image, in: CGRect(x: x, y: y, width: w, height: h))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSAttributedString(string: " \(i) ", attributes: [.font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.white, .backgroundColor: NSColor.black])
                .draw(at: NSPoint(x: Double(i % columns * side) + 4, y: Double((rows - 1 - i / columns) * side) + 4))
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let image = ctx.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.7])?.write(to: URL(fileURLWithPath: path))
    }
}

/// Layout tests only (needs SIFT_HIDE_PHOTOS or SIFT_DEMO, which also make Sift read-only).
/// SIFT_PRESS="page similar|wait 3|down 500 400|wait 8|report|up 500 400|report" sends real mouse presses to Sift's own window,
/// measured in points from its top left corner, and prints what happened.
extension DeveloperTools {
    static func press(_ model: AppModel, _ preview: PreviewController) async {
        guard PhotoLibrary.isReadOnly, let script = ProcessInfo.processInfo.environment["SIFT_PRESS"] else { return }
        func main() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.sheetParent == nil && $0.frame.height > 400 } }
        func send(_ type: NSEvent.EventType, _ x: Double, _ y: Double, clicks: Int = 1) {
            guard let main = main() else { return }
            let window = main.attachedSheet ?? main
            let point = NSPoint(x: x - (window.frame.minX - main.frame.minX), y: window.frame.height - y + (main.frame.maxY - window.frame.maxY))
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            if NSApp.isActive { NSApp.postEvent(event, atStart: false) } else { window.sendEvent(event) }
        }
        /// Draws Sift's own window (and the preview on top) into a picture file.
        func picture(_ path: String) {
            guard let main = main() else { return }
            for (i, window) in [main, main.attachedSheet].compactMap({ $0 }).enumerated() {
                guard let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: i == 0 ? path + ".png" : path + "-sheet.png"))
            }
        }
        for step in script.split(separator: "|") {
            let words = step.split(separator: " ").map(String.init), numbers = words.dropFirst().compactMap(Double.init)
            switch words.first {
            case "page":
                let pages: [String: SidebarItem] = ["quicksift": .quickSift, "marked": .marked, "similar": .similar, "duplicates": .duplicates, "videos": .videoDuplicates, "dark": .junk(.dark), "blurry": .junk(.blurry)]
                model.selection = pages[words.last ?? ""] ?? .overview
            case "wait": try? await Task.sleep(for: .seconds(numbers.first ?? 1))
            case "down" where numbers.count == 2: send(.leftMouseDown, numbers[0], numbers[1])
            case "drag" where numbers.count == 2: send(.leftMouseDragged, numbers[0], numbers[1])
            case "up" where numbers.count == 2: send(.leftMouseUp, numbers[0], numbers[1])
            case "double" where numbers.count == 2:
                for n in 1...2 { send(.leftMouseDown, numbers[0], numbers[1], clicks: n); send(.leftMouseUp, numbers[0], numbers[1], clicks: n) }
            case "compare":   // compare videos 1: opens Compare for the second group there
                let groups = words.contains("videos") ? model.videoDuplicates : words.contains("similar") ? model.similar : model.duplicates
                let n = Int(numbers.first ?? 0)
                if groups.indices.contains(n) { preview.compare = CompareSession(groups[n], model: model) }
            case "notcopies", "settle", "markall":   // notcopies videos 0: what the buttons of that group do. Made-up pictures only.
                guard DemoLibrary.isOn else { break }
                let groups = words.contains("videos") ? model.videoDuplicates : words.contains("similar") ? model.similar : model.duplicates
                let n = Int(numbers.first ?? 0)
                if words[0] == "markall" { model.markExtras(in: groups) } else if groups.indices.contains(n) {
                    let c = groups[n]
                    if words[0] == "settle" { _ = model.settle(c, keeping: [c.memberIDs[Int(numbers.last ?? 0)]]) } else { model.dismissCluster(c) }
                }
            case "showagain" where DemoLibrary.isOn: model.resetDismissed()
            case "uncompare": preview.compare = nil
            case "size" where numbers.count == 2:
                main()?.setFrame(NSRect(x: 100, y: 100, width: numbers[0], height: numbers[1]), display: true)
            case "picture": picture(step.dropFirst(8).description)
            case "peek" where numbers.count == 2:   // peek live 400 420: shows an item of that kind as if its tile were there
                let ids = words[1] == "video" ? model.videoDuplicates.flatMap(\.memberIDs) : model.similar.flatMap(\.memberIDs)
                if let id = ids.first(where: { words[1] == "video" || model.item($0)?.isLivePhoto == true }) {
                    preview.peek = Peek(id: id, tile: CGRect(x: numbers[0] - 75, y: numbers[1] - 75, width: 150, height: 150))
                }
            case "unpeek": preview.peek = nil
            case "mark": if let session = preview.session { model.toggle(session.ids[session.index]) }   // in memory only
            case "key":   // key l: a key press in the front window
                let arrows = ["left": "\u{F702}", "right": "\u{F703}", "return": "\r", "space": " "]
                if let window = main()?.attachedSheet ?? main(), let last = words.last.map({ arrows[$0] ?? $0 }) {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: words.contains("cmd") ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                        context: nil, characters: last, charactersIgnoringModifiers: last, isARepeat: false, keyCode: ["l": 37, "\u{F702}": 123, "\u{F703}": 124, "\r": 36, " ": 49, "s": 1, "c": 8, "1": 18, "2": 19][last] ?? 0) {
                            if type == .keyDown, window.performKeyEquivalent(with: event) { print("key \(last) handled"); break }
                            window.sendEvent(event)
                        }
                    }
                }
            case "front": NSApp.activate(); main()?.makeKeyAndOrderFront(nil)
            case "quit": NSApp.terminate(nil)
            case "report":
                let item = preview.peek.flatMap { model.item($0.id) }
                print("active \(NSApp.isActive) key \(main()?.isKeyWindow == true) peek \(item == nil ? "none" : item!.isVideo ? "video" : item!.isLivePhoto ? "live" : "photo") · marked \(model.marked.count) · large preview \(preview.session != nil) · groups \(model.duplicates.count)/\(model.videoDuplicates.count)/\(model.similar.count) · \(model.markedElsewhereNote ?? "none from elsewhere") · asking \(model.isConfirming), question open \(main()?.attachedSheet != nil)")
                fflush(stdout)
            default: print("unknown step \(step)")
            }
        }
    }
}
