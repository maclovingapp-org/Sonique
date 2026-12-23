// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SoniqueScripting",
    platforms: [.macOS("26.0")],
    products: [.library(name: "SoniqueScripting", targets: ["SoniqueScripting"])],
    dependencies: [
        .package(path: "../SoniqueCore"),
        .package(path: "../SoniqueDSP"),
    ],
    targets: [
        .target(
            name: "SoniqueScripting",
            dependencies: ["SoniqueCore", "SoniqueDSP"],
            resources: [.copy("Resources/Examples"), .copy("Resources/Runtime")],
            swiftSettings: [.treatAllWarnings(as: .error, .when(configuration: .release))],
            linkerSettings: [.linkedFramework("JavaScriptCore")]
        ),
        .testTarget(name: "SoniqueScriptingTests", dependencies: ["SoniqueScripting", .product(name: "SoniqueDSP", package: "SoniqueDSP")]),
    ],
    swiftLanguageModes: [.v6]
)
