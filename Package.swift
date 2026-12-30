// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CSVHelper",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "CSVHelper", targets: ["CSVHelper"])],
    targets: [
        .target(name: "CSVHelperCore", linkerSettings: [.linkedLibrary("iconv")]),
        .executableTarget(name: "CSVHelper", dependencies: ["CSVHelperCore"]),
        .testTarget(name: "CSVHelperCoreTests", dependencies: ["CSVHelperCore"]),
    ],
    swiftLanguageVersions: [.v5]
)
