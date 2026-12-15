// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PhotoSorter",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "SorterCore", targets: ["SorterCore"]),
        .executable(name: "PhotoSorter", targets: ["PhotoSorter"]),
        .executable(name: "sorter-cli", targets: ["sorter-cli"]),
    ],
    targets: [
        // All the sorting rules live here. No windows, so it can be tested anywhere.
        .target(name: "SorterCore"),
        // The Mac window (SwiftUI).
        .executableTarget(name: "PhotoSorter", dependencies: ["SorterCore"]),
        // A tiny command-line wrapper, used only for testing.
        .executableTarget(name: "sorter-cli", dependencies: ["SorterCore"]),
        .testTarget(name: "SorterCoreTests", dependencies: ["SorterCore"]),
    ]
)
