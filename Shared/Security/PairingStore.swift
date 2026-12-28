import Foundation

public struct DeviceIdentity {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// Identificador aleatório, criado na primeira execução. Não usa número de série.
    public static func current() -> DeviceIdentity {
        let key = "deviceID"
        let id = UserDefaults.standard.string(forKey: key) ?? UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return DeviceIdentity(id: id, name: Host.current().localizedName ?? "Mac")
    }
}

/// Macs já pareados. Arquivo legível só pelo usuário: com assinatura local (ad hoc), o Chaveiro
/// pediria a senha a cada nova versão do app.
public final class PairingStore {
    private struct Entry: Codable { let name: String; let secret: Data }

    private let url: URL
    private let lock = NSLock()
    private var entries: [String: Entry]

    public init(url: URL) {
        self.url = url
        entries = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    public convenience init(app: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.init(url: base.appendingPathComponent("MonitorLink/\(app)-pareados.json"))
    }

    public var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return entries.isEmpty }

    public func secret(for id: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return entries[id]?.secret
    }

    public func save(secret: Data, for id: String, name: String) {
        lock.lock(); defer { lock.unlock() }
        entries[id] = Entry(name: name, secret: secret)
        write()
    }

    public func removeAll() {
        lock.lock(); defer { lock.unlock() }
        entries = [:]
        write()
    }

    private func write() {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(entries) else { return }
        // Criado já restrito, para nunca ficar legível por outros nem por um instante.
        let temporary = folder.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: temporary.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temporary.path, url.path) != 0 { try? FileManager.default.removeItem(at: temporary) }
    }
}
