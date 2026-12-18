// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Oqto",
    platforms: [.iOS(.v16)],
    products: [
        // The app SDK: link to the app target.
        .library(name: "Oqto", targets: ["Oqto"]),
        // Delivery confirmation: link to a Notification Service Extension target.
        .library(name: "OqtoNotificationService", targets: ["OqtoNotificationService"]),
    ],
    targets: [
        // Internal: key/URL rules and HTTP shared by both libraries. Extension-safe (no UIApplication).
        .target(name: "OqtoShared"),
        .target(
            name: "Oqto",
            dependencies: ["OqtoShared"],
            // Apple's privacy manifest; Xcode merges it into each app's privacy report.
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .target(name: "OqtoNotificationService", dependencies: ["OqtoShared"]),
        .testTarget(name: "OqtoTests", dependencies: ["Oqto", "OqtoShared"]),
        .testTarget(name: "OqtoNotificationServiceTests", dependencies: ["OqtoNotificationService", "OqtoShared"]),
    ],
    swiftLanguageModes: [.v6]
)
