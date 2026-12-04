// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Airband",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "Airband", targets: ["Airband"])
    ],
    targets: [
        .executableTarget(
            name: "Airband",
            path: "Sources/Airband",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ServiceManagement"),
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
