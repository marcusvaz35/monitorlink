// swift-tools-version:5.9
// Alvo macOS 10.15 (iMac 2012). Sem async/await: exigiria embutir a biblioteca de concorrência.
import PackageDescription

let package = Package(
    name: "Receiver",
    platforms: [.macOS(.v10_15)],
    products: [.library(name: "ReceiverCore", targets: ["ReceiverCore"])],
    dependencies: [.package(path: "../Shared")],
    targets: [
        .target(name: "CatalinaSupport", path: "CatalinaSupport"),
        .target(name: "ReceiverCore",
                dependencies: ["CatalinaSupport", .product(name: "MonitorLinkShared", package: "Shared")],
                path: ".", exclude: ["App", "Interface", "Probe", "CatalinaSupport"],
                sources: ["Network", "VideoDecoder", "Renderer"]),
        .executableTarget(name: "MonitorLinkReceiver", dependencies: ["ReceiverCore"],
                          path: ".", exclude: ["Network", "VideoDecoder", "Renderer", "Probe", "CatalinaSupport", "App/Info.plist"],
                          sources: ["App", "Interface"]),
        .executableTarget(name: "MonitorLinkProbe", dependencies: ["CatalinaSupport"], path: "Probe",
                          exclude: ["Info.plist", "Resources"]),
    ]
)
