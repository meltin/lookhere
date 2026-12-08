// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LookHere",
    // Liquid Glass（glassEffect）を使うので 26 以上
    platforms: [.macOS("26.0")],
    dependencies: [
        // アプリ内の更新。scripts/bundle.sh がフレームワークを Contents/Frameworks に入れる
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "LookHere",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            // 実行時に、同梱した Sparkle.framework を見つける場所
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "LookHereTests", dependencies: ["LookHere"]),
    ]
)
