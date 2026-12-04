// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AppBasket",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AppBasket", targets: ["AppBasket"])
    ],
    targets: [
        .executableTarget(
            name: "AppBasket",
            path: "Sources/AppBasket",
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("IOKit"),
                .linkedFramework("ApplicationServices")
            ]
        )
    ]
)
