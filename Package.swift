// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DualTune",
    platforms: [
        .iOS("26.0")
    ],
    products: [
        .library(
            name: "DualTune",
            targets: ["DualTune"]
        )
    ],
    targets: [
        .target(
            name: "DualTune",
            path: "DualTune",
            exclude: [
                "App/Info.plist",
                "App/Info-xtool.plist"
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .enableUpcomingFeature("StrictConcurrency")
            ]
        )
    ]
)
