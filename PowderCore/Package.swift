// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PowderCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PowderCore", targets: ["PowderCore"])],
    targets: [
        .target(name: "PowderCore"),
        .testTarget(name: "PowderCoreTests", dependencies: ["PowderCore"], resources: [.copy("Fixtures")]),
    ]
)
