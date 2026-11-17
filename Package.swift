// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ChromeHistoryVault",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "HistoryVault", targets: ["HistoryVault"])],
    targets: [
        .target(name: "HistoryCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "HistoryVault", dependencies: ["HistoryCore"]),
        .testTarget(name: "HistoryCoreTests", dependencies: ["HistoryCore"])
    ]
)
