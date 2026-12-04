// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StemForge",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "StemForge", targets: ["StemForge"])
    ],
    targets: [
        .executableTarget(
            name: "StemForge",
            path: "Sources/StemForge"
        )
    ]
)
