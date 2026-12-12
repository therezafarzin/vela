// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacThermalMonitor",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MacThermalMonitor", targets: ["MacThermalMonitor"]),
        .library(name: "MTMCore", targets: ["MTMCore"])
    ],
    targets: [
        // All system access (sysctl, Mach, IOKit, libproc, SystemConfiguration, file scanning). No UI.
        .target(
            name: "MTMCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("AppKit")
            ]
        ),
        // SwiftUI app: state/view-models + views. Localization lives in Resources/*.lproj.
        .executableTarget(
            name: "MacThermalMonitor",
            dependencies: ["MTMCore"],
            resources: [.process("Resources")],
            linkerSettings: [.linkedFramework("UserNotifications")]
        ),
        .testTarget(name: "MTMCoreTests", dependencies: ["MTMCore"])
    ]
)
