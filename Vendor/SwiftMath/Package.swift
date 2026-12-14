// swift-tools-version: 5.7
// SwiftMath 1.7.3, vendored and trimmed for Nib (VENDORED.md). Upstream: https://github.com/mgriebling/SwiftMath
import PackageDescription

let package = Package(
    name: "SwiftMath",
    platforms: [.iOS("11.0"), .macOS("12.0")],
    products: [
        .library(name: "SwiftMath", targets: ["SwiftMath"]),
    ],
    targets: [
        .target(
            name: "SwiftMath",
            resources: [
                .copy("mathFonts.bundle")
            ]),
    ]
)
