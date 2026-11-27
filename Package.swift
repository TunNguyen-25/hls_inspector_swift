// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "HLSInspector",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "HLSInspector", targets: ["HLSInspector"]),
    ],
    targets: [
        .target(
            name: "HLSInspector",
            resources: [.copy("Dashboard")]
        ),
        .testTarget(name: "HLSInspectorTests", dependencies: ["HLSInspector"]),
    ]
)
