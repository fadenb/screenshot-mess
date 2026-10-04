// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "ScreenshotMess",
  platforms: [.macOS(.v15)],
  products: [
    .executable(name: "screenshot-mess", targets: ["ScreenshotCLI"])
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.7.0")
  ],
  targets: [
    .target(name: "ScreenshotCore"),
    .target(
      name: "ScreenshotInfrastructure", dependencies: ["ScreenshotCore"],
      linkerSettings: [.linkedLibrary("sqlite3")]),
    .executableTarget(
      name: "ScreenshotCLI",
      dependencies: [
        "ScreenshotCore", "ScreenshotInfrastructure",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]),
    .testTarget(name: "ScreenshotCoreTests", dependencies: ["ScreenshotCore"]),
    .testTarget(
      name: "ScreenshotInfrastructureTests",
      dependencies: ["ScreenshotInfrastructure"]),
  ],
  swiftLanguageModes: [.v6]
)
