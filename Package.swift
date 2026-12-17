// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Tern",
    platforms: [.macOS(.v15)],
    targets: [
        // Everything that can be tested without a window.
        .target(name: "TernCore"),
        .executableTarget(
            name: "Tern",
            dependencies: ["TernCore"],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        .testTarget(name: "TernCoreTests", dependencies: ["TernCore"]),
    ]
)
