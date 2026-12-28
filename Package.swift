// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Tern",
    platforms: [.macOS(.v15), .iOS(.v18)],
    // The iPad app uses this part; everything else is for the Mac.
    products: [.library(name: "TernInk", targets: ["TernInk"])],
    targets: [
        // Everything that can be tested without a window.
        .target(name: "TernCore"),
        // Handwriting inside PDFs, the same on the Mac and the iPad.
        .target(name: "TernInk"),
        .executableTarget(
            name: "Tern",
            dependencies: ["TernCore", "TernInk"],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        .testTarget(name: "TernCoreTests", dependencies: ["TernCore"]),
        .testTarget(name: "TernInkTests", dependencies: ["TernInk"]),
    ]
)
