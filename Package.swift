// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FarlandiOS",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "FarlandCore", targets: ["FarlandCore"])
    ],
    targets: [
        .target(name: "FarlandCore"),
        .testTarget(name: "FarlandCoreTests", dependencies: ["FarlandCore"])
    ]
)
