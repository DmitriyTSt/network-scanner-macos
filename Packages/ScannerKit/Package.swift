// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ScannerKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ScannerCore", targets: ["ScannerCore"]),
        .library(name: "ScannerNet", targets: ["ScannerNet"]),
        .library(name: "ScannerData", targets: ["ScannerData"]),
    ],
    targets: [
        .target(name: "ScannerCore"),
        .target(name: "ScannerNet", dependencies: ["ScannerCore"]),
        .target(name: "ScannerData", dependencies: ["ScannerCore"]),
        .testTarget(name: "ScannerCoreTests", dependencies: ["ScannerCore"]),
        .testTarget(name: "ScannerNetTests", dependencies: ["ScannerNet"]),
    ],
    swiftLanguageModes: [.v6]
)
