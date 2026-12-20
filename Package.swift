// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "OpenRB",
    // macOS 15 and iOS 18 for Swift's Atomic (the Synchronization module), the player's queues
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "RBSong", targets: ["RBSong"]),
        .library(name: "RBEngine", targets: ["RBEngine"]),
        .library(name: "RBMod", targets: ["RBMod"]),
        .library(name: "RBPlayer", targets: ["RBPlayer"]),
        .library(name: "RBPanel", targets: ["RBPanel"]),
        .library(name: "RBLibrary", targets: ["RBLibrary"]),
        .executable(name: "rbplay", targets: ["rbplay"]),
    ],
    targets: [
        .target(name: "RBSong"),
        .testTarget(name: "RBSongTests", dependencies: ["RBSong"]),
        .target(name: "RBEngine", dependencies: ["RBSong"]),
        .testTarget(name: "RBEngineTests", dependencies: ["RBEngine", "RBSong", "RBMod", "RBTestKit"]),
        .target(
            name: "RBMod",
            dependencies: ["RBEngine"],
            resources: [
                .copy("Resources/Standard.rbm"),
                .copy("Resources/rb20ful_window.bin"),
            ]
        ),
        .testTarget(name: "RBModTests", dependencies: ["RBMod", "RBEngine"]),
        .target(name: "RBPlayer", dependencies: ["RBEngine"]),
        // the panel's logic for the iPad app: Foundation only; RBLibrary
        // for the openers and the file write of the song session
        .target(
            name: "RBPanel",
            dependencies: ["RBPlayer", "RBEngine", "RBSong", "RBMod", "RBLibrary"],
            resources: [.copy("Resources/layout.tsv"), .copy("Resources/parts.tsv"), .copy("Resources/speckle.tsv")]
        ),
        .testTarget(
            name: "RBPanelTests",
            dependencies: ["RBPanel", "RBPlayer", "RBEngine", "RBSong", "RBMod", "RBLibrary", "RBTestKit"],
            // resvg's speckle, read by SpeckleTests from the source tree
            exclude: ["Speckle"]
        ),
        // the app's library of songs and mods and its openers:
        // Foundation only
        .target(name: "RBLibrary", dependencies: ["RBSong", "RBEngine", "RBMod"]),
        .testTarget(
            name: "RBLibraryTests",
            dependencies: ["RBLibrary", "RBSong", "RBEngine", "RBMod", "RBTestKit"]
        ),
        .executableTarget(name: "rbplay", dependencies: ["RBPlayer", "RBSong", "RBMod"]),
        // the helpers both test targets share, as the Rust repo's orb-testkit (not a product)
        .target(name: "RBTestKit", dependencies: ["RBEngine", "RBSong", "RBMod"]),
        .testTarget(
            name: "RBPlayerTests",
            dependencies: ["RBPlayer", "RBEngine", "RBSong", "RBMod", "rbplay", "RBTestKit"]
        ),
    ]
)
