// swift-tools-version: 5.9
import PackageDescription

// llama.cpp no longer ships a Package.swift of its own. The upstream-recommended way to use it
// from Swift Package Manager is the prebuilt XCFramework attached to each release.
//
// The XCFramework is downloaded once, at BUILD time, on the build machine. The app itself never
// touches the network. To upgrade, change the tag in `url` and replace `checksum` with the
// sha256 of the new zip (shown as "digest" on the GitHub release asset).
let package = Package(
    name: "LlamaKit",
    platforms: [.iOS("16.4")],
    products: [
        .library(name: "LlamaKit", targets: ["LlamaFramework"])
    ],
    targets: [
        .binaryTarget(
            name: "LlamaFramework",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b13171/llama-b13171-xcframework.zip",
            checksum: "63ce4af225bd12da9bfde5afe81bcb4e98c9e18a7d8ca6781e8dbc978870a271"
        )
    ]
)
