// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "UpdateRadar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "UpdateRadar",
            path: "Sources/UpdateRadar"
        )
    ]
)
