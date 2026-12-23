// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SoniqueUI",
    platforms: [.macOS("26.0")],
    products: [.library(name: "SoniqueUI", targets: ["SoniqueUI"])],
    dependencies: [
        .package(path: "../SoniqueCore"),
        .package(path: "../SoniqueDSP"),
        .package(path: "../SoniqueIO"),
        .package(path: "../SoniqueAudio"),
        .package(path: "../SoniqueRender"),
        .package(path: "../SoniquePlugins"),
        .package(path: "../SoniqueScripting"),
    ],
    targets: [
        .target(
            name: "SoniqueUI",
            dependencies: ["SoniqueCore", "SoniqueDSP", "SoniqueIO", "SoniqueAudio", "SoniqueRender", "SoniquePlugins", "SoniqueScripting"],
            swiftSettings: [.treatAllWarnings(as: .error, .when(configuration: .release))]
        ),
        .testTarget(name: "SoniqueUITests", dependencies: ["SoniqueUI"]),
    ],
    swiftLanguageModes: [.v6]
)
