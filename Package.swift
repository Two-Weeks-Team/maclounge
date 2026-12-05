// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacLounge",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "MacLoungeKit", targets: ["MacLoungeKit"])],
    targets: [
        .target(name: "MacLoungeKit"),
        .testTarget(name: "MacLoungeKitTests", dependencies: ["MacLoungeKit"]),
    ]
)
