// swift-tools-version:5.9
// Código comum aos dois apps. Alvo 10.15 por causa do iMac; sem async/await.
import PackageDescription

let package = Package(
    name: "Shared",
    platforms: [.macOS(.v10_15)],
    products: [.library(name: "MonitorLinkShared", targets: ["MonitorLinkShared"])],
    targets: [
        .target(name: "MonitorLinkShared", path: ".", sources: ["Protocol", "Security", "Network", "Utilities"]),
    ]
)
