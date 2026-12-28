// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VisualBinaryDiff",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "VBDCore", targets: ["VBDCore"]),
        .executable(name: "VisualBinaryDiff", targets: ["VisualBinaryDiff"])
    ],
    targets: [
        .target(
            name: "VBDCore",
            path: "Sources/VBDCore",
            linkerSettings: [
                .linkedFramework("DiskArbitration")
            ]
        ),
        .executableTarget(
            name: "VisualBinaryDiff",
            dependencies: ["VBDCore"],
            path: "Sources/VisualBinaryDiff"
        ),
        .testTarget(
            name: "VBDCoreTests",
            dependencies: ["VBDCore"],
            path: "Tests/VBDCoreTests"
        )
    ]
)
