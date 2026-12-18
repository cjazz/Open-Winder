// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenWinderKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "OpenWinderKit", targets: ["OpenWinderKit"]),
        .executable(name: "owterm", targets: ["owterm"]),
    ],
    targets: [
        .target(name: "OpenWinderKit"),
        .executableTarget(name: "owterm", dependencies: ["OpenWinderKit"]),
        .testTarget(name: "OpenWinderKitTests", dependencies: ["OpenWinderKit"]),
    ]
)
