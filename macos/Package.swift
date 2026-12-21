// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "AIUsage", platforms: [.macOS(.v15)], products: [
    .library(name: "UsageCore", targets: ["UsageCore"]),
    .executable(name: "AIUsage", targets: ["AIUsage"])
], targets: [
    .target(name: "UsageCore", linkerSettings: [.linkedLibrary("sqlite3")]),
    .executableTarget(name: "AIUsage", dependencies: ["UsageCore"]),
    .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"])
])
