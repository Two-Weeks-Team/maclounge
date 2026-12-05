// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacLounge",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "MacLoungeKit", targets: ["MacLoungeKit"]),
        .library(name: "MacLoungeHost", targets: ["MacLoungeHost"]),
    ],
    targets: [
        .target(name: "MacLoungeKit"),
        .target(name: "MacLoungeHost", dependencies: ["MacLoungeKit"]),
        .testTarget(name: "MacLoungeKitTests", dependencies: ["MacLoungeKit"]),
        .testTarget(name: "MacLoungeHostTests", dependencies: ["MacLoungeHost", "MacLoungeKit"]),
    ]
)
