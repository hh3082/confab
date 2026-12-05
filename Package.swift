// swift-tools-version:5.10
import PackageDescription

// The app is Confab; its Swift module keeps the name Roundtable it had before the rename,
// because SwiftUI keys saved window frames and restored windows by module-qualified type names.
let package = Package(
    name: "Confab",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Confab", targets: ["Roundtable"])
    ],
    targets: [
        .executableTarget(name: "Roundtable", path: "Sources/Confab")
    ]
)
