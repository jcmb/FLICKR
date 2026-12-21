// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FlickrKit",
    platforms: [
        .macOS(.v14),
        .tvOS(.v17),
        .iOS(.v17)
    ],
    products: [
        .library(name: "FlickrKit", targets: ["FlickrKit"])
    ],
    targets: [
        .target(
            name: "FlickrKit",
            path: "Sources/FlickrKit"
        ),
        .testTarget(
            name: "FlickrKitTests",
            dependencies: ["FlickrKit"],
            path: "Tests/FlickrKitTests"
        )
    ]
)
