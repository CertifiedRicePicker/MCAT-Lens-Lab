// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "LensPrototype", platforms: [.macOS(.v14)], products: [.library(name: "LensCore", targets: ["LensCore"]), .executable(name: "LensDemo", targets: ["LensDemo"])], targets: [.target(name: "LensCore"), .executableTarget(name: "LensDemo", dependencies: ["LensCore"]), .testTarget(name: "LensCoreTests", dependencies: ["LensCore"])])
