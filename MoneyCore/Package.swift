// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MoneyCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "MoneyCore", targets: ["MoneyCore"])],
    targets: [
        .target(name: "MoneyCore"),
        .testTarget(name: "MoneyCoreTests", dependencies: ["MoneyCore"]),
    ]
)
