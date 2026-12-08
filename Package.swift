// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LookHere",
    // Liquid Glass（glassEffect）を使うので 26 以上
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(name: "LookHere"),
        .testTarget(name: "LookHereTests", dependencies: ["LookHere"]),
    ]
)
