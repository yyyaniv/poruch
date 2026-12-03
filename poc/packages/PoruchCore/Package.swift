// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PoruchCore",
    platforms: [.iOS("27.0"), .macOS("26.0")],
    products: [.library(name: "PoruchCore", targets: ["PoruchCore"])],
    targets: [.target(name: "PoruchCore"), .testTarget(name: "PoruchCoreTests", dependencies: ["PoruchCore"])]
)
