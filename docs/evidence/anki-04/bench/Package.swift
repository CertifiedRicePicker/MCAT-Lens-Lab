// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReviewHistoryScaleBench",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../../../prototype")],
    targets: [
        .executableTarget(
            name: "ReviewHistoryScaleBench",
            dependencies: [.product(name: "LensCore", package: "prototype")]
        )
    ]
)
