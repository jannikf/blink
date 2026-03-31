// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "Blink",
    platforms: [
        .macOS(.v12)
    ],
    targets: [
        .executableTarget(
            name: "Blink",
            path: "Sources/Blink"
        )
    ]
)
