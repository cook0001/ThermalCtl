// swift-tools-version: 5.9
// SPDX-License-Identifier: CPAL-1.0
// Copyright (c) 2026 Daniel Cook (cook0001), d/b/a PatchCraft. All Rights Reserved.
//
// The contents of this file are subject to the Common Public Attribution License
// Version 1.0 (the "License"); you may not use this file except in compliance
// with the License. You may obtain a copy of the License at
// https://opensource.org/license/CPAL-1.0. The License is based on the Mozilla
// Public License Version 1.1 but Sections 14 and 15 have been added to cover use
// of software over a computer network and provide for limited attribution for
// the Original Developer. In addition, Exhibit A has been modified to be
// consistent with Exhibit B.
//
// Software distributed under the License is distributed on an "AS IS" basis,
// WITHOUT WARRANTY OF ANY KIND, either express or implied. See the License for
// the specific language governing rights and limitations under the License.
//
// The Original Code is ThermalCtl.
// The Initial Developer of the Original Code is Daniel Cook (cook0001).
// Commercial dual-licensing is available at https://patchcraft.dev/licensing/.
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
