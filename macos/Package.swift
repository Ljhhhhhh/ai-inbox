// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shiye",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Shiye", targets: ["Shiye"])],
    targets: [
        .executableTarget(name: "Shiye"),
        .testTarget(name: "ShiyeTests", dependencies: ["Shiye"])
    ],
    swiftLanguageModes: [.v5]
)
