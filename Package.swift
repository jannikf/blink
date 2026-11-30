// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Blink",
    platforms: [
        .macOS(.v15)
    ],
    targets: [
        .executableTarget(
            name: "Blink",
            path: "Sources/Blink"
        )
    ],
    swiftLanguageModes: [.v5]
)
