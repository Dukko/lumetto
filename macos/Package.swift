// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Lumetto",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../packages/LumettoCore")],
    targets: [.executableTarget(name: "Lumetto", dependencies: ["LumettoCore"])],
    swiftLanguageModes: [.v5]
)
