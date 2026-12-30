// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OpenCSVInExcel",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "OpenCSVInExcel", targets: ["OpenCSVInExcel"])],
    targets: [
        .target(name: "OpenCSVInExcelDarwin"),
        .target(name: "OpenCSVInExcelCore", dependencies: ["OpenCSVInExcelDarwin"], linkerSettings: [.linkedLibrary("iconv")]),
        .executableTarget(name: "OpenCSVInExcel", dependencies: ["OpenCSVInExcelCore"]),
        .testTarget(name: "OpenCSVInExcelCoreTests", dependencies: ["OpenCSVInExcelCore"]),
    ],
    swiftLanguageVersions: [.v5]
)
