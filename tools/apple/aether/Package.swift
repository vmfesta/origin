// swift-tools-version: 6.1
// Origin's bridge to AetherEngine (LGPL-3.0 with an App Store exception): HDR10, HDR10+, HLG and Dolby Vision through
// the system's own player on an Apple TV. A dynamic framework of its own, loaded at run time (video_tvos.m), so the
// engine's FFmpeg (the AetherLib* frameworks) never meets the one inside libmpv.dylib.
import PackageDescription

let package = Package(
    name: "OriginAether",
    platforms: [.tvOS("17.4")],
    products: [.library(name: "OriginAether", type: .dynamic, targets: ["OriginAether"])],
    dependencies: [
        .package(url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.87.0")
    ],
    targets: [
        .target(name: "OriginAether",
                dependencies: [.product(name: "AetherEngine", package: "AetherEngine")],
                swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
