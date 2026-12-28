// swift-tools-version:5.9
// Pacote do Sender (MacBook) e dos testes. Receiver e Shared têm pacotes próprios,
// porque o alvo mínimo é definido por pacote e o iMac exige macOS 10.15.
import PackageDescription

let shared = Target.Dependency.product(name: "MonitorLinkShared", package: "Shared")

let package = Package(
    name: "MonitorLink",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "Shared"), .package(path: "Receiver")],
    targets: [
        .target(name: "VirtualDisplayBridge", path: "Sender/VirtualDisplay/Bridge",
                linkerSettings: [.linkedFramework("CoreGraphics")]),
        .target(name: "VirtualDisplay", dependencies: ["VirtualDisplayBridge"],
                path: "Sender/VirtualDisplay/Core"),
        .target(name: "SenderCore", dependencies: [shared], path: "Sender",
                exclude: ["App", "Interface", "VirtualDisplay", "Info.plist"],
                sources: ["ScreenCapture", "VideoEncoder", "Network", "Discovery"]),
        .executableTarget(name: "MonitorLinkSender", dependencies: ["VirtualDisplay", "SenderCore", shared],
                          path: "Sender",
                          exclude: ["VirtualDisplay", "ScreenCapture", "VideoEncoder", "Network", "Discovery", "Info.plist"],
                          sources: ["App", "Interface"]),
        .executableTarget(name: "VirtualDisplaySelfTest", dependencies: ["VirtualDisplay"],
                          path: "Tests/VirtualDisplaySelfTest"),
        .executableTarget(name: "SharedSelfTest", dependencies: [shared], path: "Tests/SharedSelfTest"),
        .executableTarget(name: "StreamSelfTest",
                          dependencies: ["VirtualDisplay", "SenderCore", shared, .product(name: "ReceiverCore", package: "Receiver")],
                          path: "Tests/StreamSelfTest"),
        .executableTarget(name: "NetworkProbe", path: "Tests/NetworkProbe"),
    ]
)
