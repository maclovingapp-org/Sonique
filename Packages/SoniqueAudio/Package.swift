// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SoniqueAudio",
    platforms: [.macOS("26.0")],
    products: [.library(name: "SoniqueAudio", targets: ["SoniqueAudio"])],
    dependencies: [
        .package(path: "../SoniqueCore"),
        .package(path: "../SoniqueDSP"),
    ],
    targets: [
        .target(
            name: "SoniqueAudio",
            dependencies: ["SoniqueCore", "SoniqueDSP"],
            swiftSettings: [.treatAllWarnings(as: .error, .when(configuration: .release))]
        ),
        .testTarget(name: "SoniqueAudioTests", dependencies: ["SoniqueAudio"]),
    ],
    swiftLanguageModes: [.v6]
)
