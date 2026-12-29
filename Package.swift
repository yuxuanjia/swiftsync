// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftSync",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "SwiftSync", targets: ["SwiftSync"]),
        .executable(name: "rehearsal", targets: ["Rehearsal"]),
    ],
    targets: [
        .target(name: "SwiftSync"),
        .executableTarget(name: "Rehearsal", dependencies: ["SwiftSync"]),
        .testTarget(name: "SwiftSyncTests", dependencies: ["SwiftSync"]),
    ]
)
