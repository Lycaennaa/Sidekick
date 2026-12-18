// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VoiceIsolatorMetal",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "VoiceIsolatorMetal", targets: ["VoiceIsolatorMetal"]),
    ],
    targets: [
        .target(
            name: "VoiceIsolatorMetal",
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Foundation"),
            ]
        ),
    ]
)
