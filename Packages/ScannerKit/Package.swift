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
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
    ],
    targets: [
        .target(name: "ScannerCore", resources: [
            .copy("Resources/oui.tsv"),
            .copy("Resources/recognition_rules.json"),
            .copy("Resources/service_rules.json"),
        ]),
        .target(name: "ScannerNet", dependencies: ["ScannerCore"]),
        .target(name: "ScannerData", dependencies: [
            "ScannerCore",
            .product(name: "GRDB", package: "GRDB.swift"),
        ]),
        .testTarget(name: "ScannerCoreTests", dependencies: ["ScannerCore"]),
        .testTarget(name: "ScannerNetTests", dependencies: ["ScannerNet"]),
        .testTarget(name: "ScannerDataTests", dependencies: [
            "ScannerData",
            .product(name: "GRDB", package: "GRDB.swift"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
