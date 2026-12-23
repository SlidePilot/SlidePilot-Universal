// swift-tools-version: 6.2
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
]

// The CloudKit transport of iCloud sync (ADR 0025): the logic that translates between
// CKSyncEngine and SyncTransport, and the thin adapter that alone touches CloudKit.
let package = Package(
    name: "SlidePilotCloudSync",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "SlidePilotCloudSync", targets: ["SlidePilotCloudSync"]),
    ],
    dependencies: [
        .package(path: "../SlidePilotCore"),
    ],
    targets: [
        .target(
            name: "SlidePilotCloudSync",
            dependencies: [
                .product(name: "SlidePilotCore", package: "SlidePilotCore"),
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SlidePilotCloudSyncTests",
            dependencies: [
                "SlidePilotCloudSync",
                .product(name: "SlidePilotCore", package: "SlidePilotCore"),
            ],
            swiftSettings: swiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
