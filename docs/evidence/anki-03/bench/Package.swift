// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReviewHistoryBench",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../../../prototype")],
    targets: [
        .executableTarget(
            name: "ReviewHistoryBench",
            dependencies: [.product(name: "LensCore", package: "prototype")]
        )
    ]
)
