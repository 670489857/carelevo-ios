// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CareLevoKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "CareLevoKit", targets: ["CareLevoKit"])
    ],
    targets: [
        .target(name: "CareLevoKit"),
        .testTarget(name: "CareLevoKitTests", dependencies: ["CareLevoKit"])
    ]
)
