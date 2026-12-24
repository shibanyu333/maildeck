// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MailDeck",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MailDeck", targets: ["MailDeck"])
    ],
    targets: [
        .executableTarget(
            name: "MailDeck",
            path: "Sources/MailDeck",
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("WebKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        )
    ]
)
