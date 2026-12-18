// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Huddle",
    platforms: [.macOS(.v12)],
    dependencies: [
        .package(path: "Vendor/MatrixRustSDK"),
        // Updates: Check for Updates, and installing them. Bundled into the app by build-app.sh.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.4"),
        // Observation for macOS 13: Point-Free's backport, which hands over to Apple's own on
        // macOS 14 and later. Views that read the app's state wrap their content in
        // WithPerceptionTracking, which is how macOS 13 notices what they read.
        .package(url: "https://github.com/pointfreeco/swift-perception", from: "1.3.0"),
        // Perception's own way of reporting state a view reads without tracking it; Dev builds
        // print those reports (PerceptionCheck.swift).
        .package(url: "https://github.com/pointfreeco/xctest-dynamic-overlay", from: "1.2.2"),
    ],
    targets: [
        .executableTarget(
            name: "Huddle",
            dependencies: [
                .product(name: "MatrixRustSDK", package: "MatrixRustSDK"),
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "Perception", package: "swift-perception"),
                .product(name: "IssueReporting", package: "xctest-dynamic-overlay"),
            ],
            path: "Sources/Huddle",
            // Sparkle.framework goes in the app's Frameworks folder (Scripts/build-app.sh).
            // Release builds export only `_main`, dropping ~17k unused Rust/Swift dynamic symbols.
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                .unsafeFlags(["-Xlinker", "-exported_symbol", "-Xlinker", "_main"], .when(configuration: .release)),
            ]
        ),
        // swift test: what can be checked without a server, the security fixes above all.
        // Tests use temporary folders only: run outside the app, Huddle takes itself for the
        // release build, whose data is the user's.
        .testTarget(
            name: "HuddleTests",
            dependencies: [
                "Huddle",
                .product(name: "MatrixRustSDK", package: "MatrixRustSDK"),
                .product(name: "Perception", package: "swift-perception"),
            ],
            path: "Tests/HuddleTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
