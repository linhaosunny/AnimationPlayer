// swift-tools-version: 5.9

import PackageDescription

// scripts/APLibPAGDependency.sh changes this setting for offline builds.
let useBundledLibpag = false
let libpag: Target = useBundledLibpag
    ? .binaryTarget(name: "libpag", path: "Vendor/libpag.xcframework")
    : .binaryTarget(
        name: "libpag",
        url: "https://github.com/Tencent/libpag/releases/download/v4.5.106/libpag_4.5.106_ios_arm64_x86_64_static.zip",
        checksum: "fcd1a8c65dcdf5838e179610747266708d938a5ee6a2412710bbe0ec3eea09b8"
    )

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
        libpag,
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
