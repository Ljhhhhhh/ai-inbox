// swift-tools-version: 5.9
import PackageDescription
import Foundation

let package = Package(
    name: "Fubiao",
    platforms: [.macOS(.v13), .iOS(.v17)],
    targets: [
        .target(name: "Fubiao", path: ".",
                exclude: ["App/FubiaoApp.swift", "App/PrivacyInfo.xcprivacy", "Configuration", "Fubiao.xcodeproj", "ShareExtension/ShareViewController.swift", "ShareExtension/SharePanel.swift",
                          "ShareExtension/SurfBand.swift", "Widget", "acceptance.py", "archive.py",
                          "Tests", "README.md", "generate-project.py", "Features", "Design", "Resources", "UITests"].filter { FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent($0).path) },
                sources: ["Core", "Storage", "Services", "App", "ShareExtension/ShareIntake.swift", "ShareExtension/ShareSession.swift"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "FubiaoStoreTests", dependencies: ["Fubiao"], path: "Tests/Store"),
        .testTarget(name: "FubiaoAppTests", dependencies: ["Fubiao"], path: "Tests/App")
    ],
    swiftLanguageVersions: [.v5]
)
