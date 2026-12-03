// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Roundtable",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Roundtable", path: "Sources/Roundtable")
    ]
)
