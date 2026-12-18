// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ATP",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "ATP", targets: ["ATP"]),
        .library(name: "ATPCore", targets: ["ATPCore"]),
    ],
    targets: [
        .target(
            name: "CMPVHeaders",
            publicHeadersPath: "include"
        ),
        .target(
            name: "ATPCore"
        ),
        .executableTarget(
            name: "ATP",
            dependencies: ["ATPCore", "CMPVHeaders"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("OpenGL"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .testTarget(
            name: "ATPCoreTests",
            dependencies: ["ATPCore"]
        ),
    ]
)
