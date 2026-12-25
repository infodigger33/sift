// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Sift",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    // Swift 5 language mode: Photos and Vision callbacks are simpler without strict concurrency checking.
    products: [
        .executable(name: "Sift", targets: ["Sift"]),
        // Shared with the iPhone app (iOS/Sift.xcodeproj).
        .library(name: "SiftCore", targets: ["SiftCore"]),
        .executable(name: "sift-probe", targets: ["sift-probe"]),
    ],
    targets: [
        // Pure analysis + grouping logic. No Photos library access, so it can be tested on image files.
        .target(name: "SiftCore"),
        // The macOS app (bundled into Sift.app by build.sh).
        // AVKit must be linked explicitly: SwiftUI's VideoPlayer only references it indirectly, so the linker drops
        // it, and the app crashes the first time a video is shown.
        .executableTarget(name: "Sift", dependencies: ["SiftCore"], linkerSettings: [.linkedFramework("AVKit")]),
        // Developer tool: runs the same analysis on a folder of image files, for calibration.
        .executableTarget(name: "sift-probe", dependencies: ["SiftCore"]),
        .testTarget(name: "SiftCoreTests", dependencies: ["SiftCore"]),
    ],
    swiftLanguageModes: [.v5]
)
