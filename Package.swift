// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "CodexQuotaBar",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "CodexQuotaBar", targets: ["CodexQuotaBar"]),
        .executable(name: "CodexQuotaProbe", targets: ["CodexQuotaProbe"]),
    ],
    targets: [
        .target(name: "QuotaZstd", path: "Sources/Vendor/zstd", exclude: ["LICENSE"]),
        .target(name: "CodexQuotaCore", dependencies: ["QuotaZstd"]),
        .executableTarget(
            name: "CodexQuotaBar",
            dependencies: ["CodexQuotaCore"]
        ),
        .executableTarget(
            name: "CodexQuotaProbe",
            dependencies: ["CodexQuotaCore"]
        ),
    ]
)
