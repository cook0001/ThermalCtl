// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ThermalCtl",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "ThermalCtlCore", targets: ["ThermalCtlCore"]),
        .executable(name: "thermalctld", targets: ["thermalctld"]),
        .executable(name: "thermalctl", targets: ["thermalctl"]),
        .executable(name: "ThermalCtlApp", targets: ["ThermalCtlApp"]),
    ],
    targets: [
        .target(
            name: "CSMC",
            path: "Sources/CSMC",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(
            name: "ThermalCtlCore",
            dependencies: ["CSMC"],
            path: "Sources/ThermalCtlCore"
        ),
        .executableTarget(
            name: "thermalctld",
            dependencies: ["ThermalCtlCore"],
            path: "Sources/thermalctld"
        ),
        .executableTarget(
            name: "thermalctl",
            dependencies: ["ThermalCtlCore"],
            path: "Sources/thermalctl"
        ),
        .executableTarget(
            name: "ThermalCtlApp",
            dependencies: ["ThermalCtlCore"],
            path: "Sources/ThermalCtlApp"
        ),
        .testTarget(
            name: "ThermalCtlCoreTests",
            dependencies: ["ThermalCtlCore"],
            path: "Tests/ThermalCtlCoreTests"
        ),
    ]
)
