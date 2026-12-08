// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "AnimationPlayer",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "AnimationPlayer", targets: ["AnimationPlayer"]),
        .library(name: "APCore", targets: ["APCore"]),
        .library(name: "APGIF", targets: ["APGIF"]),
        .library(name: "APPAG", targets: ["APPAG"]),
        .library(name: "APVAP", targets: ["APVAP"]),
        .library(name: "APSVGA", targets: ["APSVGA"])
    ],
    targets: [
        .target(name: "APCore", resources: [.copy("Resources/PrivacyInfo.xcprivacy")]),
        .target(name: "APGIF", dependencies: ["APCore"]),
        .binaryTarget(name: "libpag", path: "Vendor/libpag.xcframework"),
        .target(
            name: "APPAG",
            dependencies: ["APCore", "libpag"],
            resources: [.copy("Resources/PrivacyInfo.xcprivacy")],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("compression"),
                .linkedLibrary("z"),
                .linkedFramework("CoreText"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("OpenGLES"),
                .linkedFramework("VideoToolbox")
            ]
        ),
        .target(name: "APVAP", dependencies: ["APCore"]),
        .target(name: "APSVGA", dependencies: ["APCore"]),
        .target(name: "AnimationPlayer", dependencies: ["APCore", "APGIF", "APPAG", "APVAP", "APSVGA"]),
        .testTarget(name: "APCoreTests", dependencies: ["APCore", "APVAP"])
    ]
)
