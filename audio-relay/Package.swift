// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "tv-audio",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "tv-audio",
            path: "Sources/tv-audio"
        )
    ]
)
