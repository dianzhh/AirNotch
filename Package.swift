// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AirNotch",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AirNotch", targets: ["AirNotch"])
    ],
    targets: [
        .executableTarget(
            name: "AirNotch",
            path: "Sources/AirNotch",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Quartz"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("UserNotifications")
            ]
        )
    ]
)
