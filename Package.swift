// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacLounge",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "MacLoungeKit", targets: ["MacLoungeKit"]),
        .library(name: "MacLoungeHost", targets: ["MacLoungeHost"]),
        .library(name: "MacFreeSpace", targets: ["MacFreeSpace"]),
        .executable(name: "maclounge-job", targets: ["StorageJobRunner"]),
    ],
    targets: [
        .target(name: "MacLoungeKit"),
        .executableTarget(name: "StorageJobRunner", dependencies: ["MacLoungeKit", "MacFreeSpace"]),
        .target(name: "MacLoungeHost", dependencies: ["MacLoungeKit"]),
        .target(name: "MacFreeSpace", dependencies: ["MacLoungeKit"], resources: [.copy("Engine")]),
        .testTarget(name: "MacFreeSpaceTests", dependencies: ["MacFreeSpace"]),
        .testTarget(name: "MacLoungeKitTests", dependencies: ["MacLoungeKit"]),
        .testTarget(name: "MacLoungeHostTests", dependencies: ["MacLoungeHost", "MacLoungeKit"]),
    ]
)
