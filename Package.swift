// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FarlandiOS",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "FarlandCore", targets: ["FarlandCore"]),
        .library(name: "FarlandOrig", targets: ["FarlandOrig"])
    ],
    targets: [
        .target(name: "FarlandCore"),
        // Original-binary player (x86 interpreter + Win32 HLE), plain C API in include/ft_orig.h.
        .target(
            name: "FarlandOrig",
            path: "Sources/FarlandOrig",
            publicHeadersPath: "include",
            cxxSettings: [.headerSearchPath(".")],
            linkerSettings: [.linkedLibrary("z")]
        ),
        .testTarget(name: "FarlandCoreTests", dependencies: ["FarlandCore"])
    ],
    cxxLanguageStandard: .cxx17
)
