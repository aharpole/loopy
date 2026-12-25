// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Loopy",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Loopy", targets: ["Loopy"])
    ],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1")],
    targets: [
        .executableTarget(name: "Loopy", dependencies: ["Sparkle"])
    ]
)
