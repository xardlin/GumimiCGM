// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "GumimiCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "SibionicsKit",
            targets: ["SibionicsKit"]
        ),
    ],
    targets: [
        .target(
            name: "CSibionicsEngine",
            path: "Sources/CSibionicsEngine",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .unsafeFlags(["-O2", "-ffp-contract=off"]),
            ]
        ),
        .target(
            name: "SibionicsKit",
            dependencies: ["CSibionicsEngine"],
            path: "Sources/SibionicsKit"
        ),
        .testTarget(
            name: "SibionicsKitTests",
            dependencies: ["SibionicsKit"],
            path: "Tests/SibionicsKitTests",
            resources: [
                .copy("Fixtures"),
            ]
        ),
    ]
)
