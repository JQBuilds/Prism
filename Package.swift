// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Prism",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "PrismCore", targets: ["PrismCore"]),
        .library(name: "PrismProxy", targets: ["PrismProxy"]),
        .library(name: "PrismServiceStatus", targets: ["PrismServiceStatus"]),
        .library(name: "PrismMetrics", targets: ["PrismMetrics"]),
        .library(name: "PrismNetworking", targets: ["PrismNetworking"]),
        .library(name: "PrismStorage", targets: ["PrismStorage"]),
        .library(name: "PrismUI", targets: ["PrismUI"]),
        .executable(name: "Prism", targets: ["PrismApp"]),
    ],
    targets: [
        .target(name: "PrismCore"),
        .target(name: "PrismProxy", dependencies: ["PrismCore"]),
        .target(name: "PrismServiceStatus", dependencies: ["PrismCore", "PrismProxy"]),
        .target(name: "PrismMetrics", dependencies: ["PrismCore"]),
        .target(name: "PrismNetworking", dependencies: ["PrismCore", "PrismProxy"]),
        .target(name: "PrismStorage", dependencies: ["PrismCore", "PrismMetrics"]),
        .target(name: "PrismUI", dependencies: ["PrismCore", "PrismMetrics"]),
        .executableTarget(name: "PrismApp", dependencies: [
            "PrismCore", "PrismProxy", "PrismMetrics", "PrismNetworking", "PrismStorage", "PrismUI",
            "PrismServiceStatus",
        ]),
        .testTarget(name: "PrismCoreTests", dependencies: ["PrismCore"]),
        .testTarget(name: "PrismAppTests", dependencies: ["PrismApp", "PrismCore", "PrismProxy"]),
        .testTarget(name: "PrismProxyTests", dependencies: ["PrismCore", "PrismProxy"]),
        .testTarget(name: "PrismServiceStatusTests", dependencies: ["PrismCore", "PrismProxy", "PrismServiceStatus"]),
        .testTarget(name: "PrismMetricsTests", dependencies: ["PrismCore", "PrismMetrics"]),
        .testTarget(name: "PrismNetworkingTests", dependencies: ["PrismCore", "PrismProxy", "PrismNetworking"]),
        .testTarget(name: "PrismStorageTests", dependencies: ["PrismCore", "PrismMetrics", "PrismStorage"]),
        .testTarget(name: "PrismUITests", dependencies: ["PrismCore", "PrismMetrics", "PrismUI"]),
    ],
    swiftLanguageModes: [.v6]
)
