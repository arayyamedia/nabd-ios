// swift-tools-version:5.9
// Nabd for iOS: push notifications, Live Activities and delivery receipts, from https://trynabd.com.
import PackageDescription

let package = Package(
  name: "Nabd",
  // macOS is listed only so `swift test` runs the platform-free core on a Mac; the SDK itself is for iPhone.
  platforms: [.iOS(.v15), .macOS(.v12)],
  products: [
    .library(name: "Nabd", targets: ["Nabd"]),
    // for your Notification Service Extension target (pictures, buttons, badge, «delivered»)
    .library(name: "NabdNotificationService", targets: ["NabdNotificationService"]),
  ],
  targets: [
    .target(name: "Nabd", resources: [.copy("Resources/PrivacyInfo.xcprivacy")]),
    .target(name: "NabdNotificationService", resources: [.copy("Resources/PrivacyInfo.xcprivacy")]),
    .testTarget(name: "NabdTests", dependencies: ["Nabd"]),
  ]
)
