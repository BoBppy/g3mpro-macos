// swift-tools-version: 6.0
import Foundation
import PackageDescription

let hidapiPrefix = ProcessInfo.processInfo.environment["HIDAPI_PREFIX"] ?? "/opt/homebrew/opt/hidapi"

let package = Package(
    name: "G3MProControl",
    platforms: [.macOS("26.0")],
    targets: [
        .target(
            name: "G3MCore",
            path: "Sources/G3MCore"
        ),
        .target(
            name: "CHIDBridge",
            path: "Sources/CHIDBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(hidapiPrefix)/include"])
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(hidapiPrefix)/lib", "-lhidapi"])
            ]
        ),
        .executableTarget(
            name: "G3MProControl",
            dependencies: ["CHIDBridge", "G3MCore"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreBluetooth"),
                .unsafeFlags(["-L\(hidapiPrefix)/lib", "-lhidapi"])
            ]
        ),
        .executableTarget(
            name: "G3MCoreRegression",
            dependencies: ["G3MCore"],
            path: "Tests/G3MCoreRegression"
        )
    ]
)
