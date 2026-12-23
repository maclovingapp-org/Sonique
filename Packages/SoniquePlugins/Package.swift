// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SoniquePlugins",
    platforms: [.macOS("26.0")],
    products: [.library(name: "SoniquePlugins", targets: ["SoniquePlugins"])],
    dependencies: [
        .package(path: "../SoniqueCore"),
        .package(path: "../SoniqueDSP"),
    ],
    targets: [
        // Plain-C real-time render trampoline (no ARC / Objective-C messaging on the audio thread).
        .target(name: "CSoniqueAURender"),
        .target(
            name: "SoniquePlugins",
            dependencies: ["SoniqueCore", "SoniqueDSP", "CSoniqueAURender"],
            swiftSettings: [.treatAllWarnings(as: .error, .when(configuration: .release))],
            linkerSettings: [
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("CoreAudioKit"),
                .linkedFramework("AppKit"),
            ]
        ),
        .testTarget(name: "SoniquePluginsTests", dependencies: ["SoniquePlugins", "CSoniqueAURender"]),
    ],
    swiftLanguageModes: [.v6]
)
