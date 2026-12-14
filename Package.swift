// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ZMTranslate",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ZMTranslateCore",
            targets: ["ZMTranslateCore"]
        ),
        .executable(
            name: "ZMTranslate",
            targets: ["ZMTranslateApp"]
        )
    ],
    targets: [
        .target(
            name: "ZMTranslateCore",
            path: "Sources/ZMTranslateCore"
        ),
        .executableTarget(
            name: "ZMTranslateApp",
            dependencies: ["ZMTranslateCore"],
            path: "Sources/ZMTranslateApp"
        ),
        .testTarget(
            name: "ZMTranslateCoreTests",
            dependencies: ["ZMTranslateCore"],
            path: "Tests/ZMTranslateCoreTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
