// swift-tools-version: 6.2
import PackageDescription

/// Vendored upstream C code is compiled unmodified with warnings suppressed (see DECISIONS.md).
let vendoredC: [CSetting] = [.unsafeFlags(["-w"])]

let package = Package(
    name: "SoniqueIO",
    platforms: [.macOS("26.0")],
    products: [.library(name: "SoniqueIO", targets: ["SoniqueIO"])],
    dependencies: [
        .package(path: "../SoniqueCore"),
        .package(path: "../SoniqueDSP"),
        // LAME, linked dynamically (LGPL).
        .package(path: "../SoniqueLAME"),
    ],
    targets: [
        // libogg 1.3.5 (BSD-3-Clause).
        .target(name: "COgg", path: "Sources/COgg", cSettings: vendoredC),
        // libvorbis 1.3.7 + vorbisenc + vorbisfile (BSD-3-Clause).
        .target(
            name: "CVorbis",
            dependencies: ["COgg"],
            path: "Sources/CVorbis",
            exclude: ["books", "modes"],
            cSettings: vendoredC + [.headerSearchPath(".")]
        ),
        // License texts of the bundled libraries, exposed via `Bundle.module`.
        .target(
            name: "SoniqueIOLicenses",
            path: "Licenses",
            resources: [
                .copy("LAME-COPYING.txt"),
                .copy("libogg-COPYING.txt"),
                .copy("libvorbis-COPYING.txt"),
                .copy("Sparkle-LICENSE.txt"),
            ]
        ),
        .target(
            name: "SoniqueIO",
            dependencies: ["SoniqueCore", "SoniqueDSP", .product(name: "SoniqueLAME", package: "SoniqueLAME"), "COgg", "CVorbis", "SoniqueIOLicenses"],
            swiftSettings: [.treatAllWarnings(as: .error, .when(configuration: .release))],
            linkerSettings: [
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(name: "SoniqueIOTests", dependencies: ["SoniqueIO"]),
    ],
    swiftLanguageModes: [.v6]
)
