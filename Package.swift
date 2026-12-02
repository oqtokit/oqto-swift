// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Oqto",
    platforms: [.iOS(.v16)],
    products: [
        .library(name: "Oqto", targets: ["Oqto"])
    ],
    targets: [
        .target(
            name: "Oqto",
            // Apple's privacy manifest; Xcode merges it into each app's privacy report.
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(name: "OqtoTests", dependencies: ["Oqto"])
    ],
    swiftLanguageModes: [.v6]
)
