// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenWinderKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "OpenWinderKit", targets: ["OpenWinderKit"]),
        .library(name: "OpenWinderUI", targets: ["OpenWinderUI"]),
        .executable(name: "owterm", targets: ["owterm"]),
        .executable(name: "OpenWinderApp", targets: ["OpenWinderApp"]),
    ],
    targets: [
        .target(name: "OpenWinderKit"),
        .executableTarget(name: "owterm", dependencies: ["OpenWinderKit"]),
        .target(name: "OpenWinderUI", dependencies: ["OpenWinderKit"]),
        .executableTarget(name: "OpenWinderApp", dependencies: ["OpenWinderUI"]),
        .testTarget(name: "OpenWinderKitTests", dependencies: ["OpenWinderKit", "OpenWinderUI"]),
    ]
)
