// swift-tools-version: 6.0
import PackageDescription

// Data, sync and rules of the app without any interface. It also builds on Linux.
let package = Package(
    name: "RunLeoCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "RunLeoCore", targets: ["RunLeoCore"])],
    targets: [
        .target(name: "RunLeoCore"),
        .testTarget(name: "RunLeoCoreTests", dependencies: ["RunLeoCore"]),
    ],
    swiftLanguageModes: [.v5]
)
