// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SoniqueDSP",
    platforms: [.macOS("26.0")],
    products: [.library(name: "SoniqueDSP", targets: ["SoniqueDSP"])],
    targets: [
        .target(
            name: "SoniqueDSP",
            swiftSettings: [.treatAllWarnings(as: .error, .when(configuration: .release))]
        ),
        .testTarget(name: "SoniqueDSPTests", dependencies: ["SoniqueDSP"]),
    ],
    swiftLanguageModes: [.v6]
)
