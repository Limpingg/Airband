// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Airband",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Airband", targets: ["Airband"])
    ],
    targets: [
        .executableTarget(
            name: "Airband",
            path: "Sources/Airband",
            resources: [.process("Resources")],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit")
            ]
        ),
        .testTarget(
            name: "AirbandTests",
            dependencies: ["Airband"],
            path: "Tests/AirbandTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
