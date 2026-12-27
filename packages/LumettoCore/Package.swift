// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "LumettoCore",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "LumettoCore", targets: ["LumettoCore"])],
    targets: [
        .target(name: "LumettoCore"),
        .testTarget(name: "LumettoCoreTests", dependencies: ["LumettoCore"]),
    ],
    swiftLanguageModes: [.v5]
)
