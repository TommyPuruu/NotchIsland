// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotchIsland",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "NotchIsland", targets: ["NotchIsland"])
    ],
    targets: [
        .executableTarget(
            name: "NotchIsland",
            path: "Sources/NotchIsland",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreMediaIO"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AVKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("PDFKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("WeatherKit"),
                .linkedFramework("EventKit"),
                .linkedFramework("MapKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("WidgetKit")
            ]
        )
    ]
)
