// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AluKit",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AluKit", targets: ["AluKit"])],
    targets: [
        .target(name: "AluKit", resources: [.process("AluShader.metal")]),
        .testTarget(name: "AluKitTests", dependencies: ["AluKit"]),
    ]
)
