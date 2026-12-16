// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "HeyJobsKIBar",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "HeyJobsKIBar",
            path: "Sources/HeyJobsKIBar"
        )
    ]
)
