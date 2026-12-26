// swift-tools-version: 6.0
import PackageDescription

// Data, encryption, sync and rules of the app without any interface. It also builds on Linux, where Apple's own library
// for encryption comes as a package.
#if os(Linux)
let crypto: [Package.Dependency] = [.package(url: "https://github.com/apple/swift-crypto", from: "3.12.0")]
let library: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto")]
#else
let crypto: [Package.Dependency] = []
let library: [Target.Dependency] = []
#endif

let package = Package(
    name: "AsterleoCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "AsterleoCore", targets: ["AsterleoCore"])],
    dependencies: crypto,
    targets: [
        .target(name: "AsterleoCore", dependencies: library),
        .testTarget(name: "AsterleoCoreTests", dependencies: ["AsterleoCore"]),
    ],
    swiftLanguageModes: [.v5]
)
