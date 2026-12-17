// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Embed an Info.plist in the CLI binary so macOS has a camera-usage string to show.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let infoPlist = "\(root)/Sources/handsfull/Info.plist"

let package = Package(
    name: "HandsFull",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "handsfull", targets: ["handsfull"]),
    ],
    targets: [
        // Pure gesture logic: no camera, no OS side effects. Unit-tested.
        .target(name: "HandsFullCore"),
        // Camera + Vision + event injection + menu bar.
        .executableTarget(
            name: "handsfull",
            dependencies: ["HandsFullCore"],
            exclude: ["Info.plist"],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                              "-Xlinker", "__info_plist", "-Xlinker", infoPlist]),
            ]
        ),
        .testTarget(name: "HandsFullCoreTests", dependencies: ["HandsFullCore"]),
    ],
    swiftLanguageModes: [.v5]
)
