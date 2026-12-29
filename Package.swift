// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vozconmigo",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "VozconmigoCore", targets: ["VozconmigoCore"])],
    targets: [
        .target(name: "VozDSP"),
        .target(name: "VozconmigoCore", dependencies: ["VozDSP"]),
        .testTarget(name: "VozconmigoCoreTests", dependencies: ["VozconmigoCore"]),
    ]
)
