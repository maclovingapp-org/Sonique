// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SoniqueCore",
    platforms: [.macOS("26.0")],
    products: [.library(name: "SoniqueCore", targets: ["SoniqueCore"])],
    dependencies: [.package(path: "../SoniqueDSP")],
    targets: [
        .target(
            name: "SoniqueCore",
            dependencies: ["SoniqueDSP"],
            swiftSettings: [.treatAllWarnings(as: .error, .when(configuration: .release))]
        ),
        .testTarget(name: "SoniqueCoreTests", dependencies: ["SoniqueCore"]),
    ],
    swiftLanguageModes: [.v6]
)
