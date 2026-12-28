import Foundation
import MonitorLinkShared

/// Abrir ao iniciar a sessão, por LaunchAgent do usuário (o Catalina não tem SMAppService).
enum LoginItem {
    private static let label = "app.monitorlink.receiver"
    private static var url: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool { FileManager.default.fileExists(atPath: url.path) }

    static func set(_ enabled: Bool) throws {
        guard enabled else { return try FileManager.default.removeItem(at: url) }
        let app = Bundle.main.bundlePath
        guard app.hasSuffix(".app"), !app.contains("/AppTranslocation/") else {
            throw WireError("Mova o MonitorLink Receiver para a pasta Aplicativos, abra-o de lá e tente de novo.")
        }
        let job: [String: Any] = ["Label": label, "ProgramArguments": ["/usr/bin/open", app], "RunAtLoad": true]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: url, options: .atomic)
    }
}
