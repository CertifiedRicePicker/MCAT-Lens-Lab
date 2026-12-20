// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RecallBench",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../../../prototype")],
    targets: [
        .executableTarget(
            name: "RecallBench",
            dependencies: [.product(name: "LensCore", package: "prototype")]
        )
    ]
)
