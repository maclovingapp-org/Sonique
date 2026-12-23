// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SoniqueRender",
    platforms: [.macOS("26.0")],
    products: [.library(name: "SoniqueRender", targets: ["SoniqueRender"])],
    dependencies: [
        .package(path: "../SoniqueCore"),
        .package(path: "../SoniqueDSP"),
    ],
    targets: [
        .target(
            name: "SoniqueRender",
            dependencies: ["SoniqueCore", "SoniqueDSP"],
            swiftSettings: [.treatAllWarnings(as: .error, .when(configuration: .release))]
        ),
        .testTarget(name: "SoniqueRenderTests", dependencies: ["SoniqueRender", "SoniqueCore", "SoniqueDSP"]),
    ],
    swiftLanguageModes: [.v6]
)
