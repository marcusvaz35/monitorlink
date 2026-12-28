import CryptoKit
import Foundation

public struct SessionKeys {
    public let session: UInt32
    public let controlOut, controlIn: SymmetricKey
    public let videoOut, videoIn: SymmetricKey
}

public enum LinkRole { case sender, receiver }

/// Acordo de chaves X25519 efêmero.
///
/// Primeira vez: os dois lados mostram um código de 6 dígitos derivado de toda a troca, e a pessoa
/// confirma que são iguais. O Sender se compromete com a própria chave antes de ver a do Receiver,
/// então um intermediário só tem 1 chance em 1.000.000 de acertar o código.
/// Depois: o segredo guardado no pareamento autentica os dois lados, sem nova pergunta.
public final class Handshake {
    struct Hello: Codable { let version: UInt8; let id: String; let name: String; let commitment: Data }
    struct Welcome: Codable { let version: UInt8; let id: String; let name: String; let publicKey: Data; let nonce: Data; let knowsPeer: Bool }
    struct Reveal: Codable { let publicKey: Data; let nonce: Data; let knowsPeer: Bool }
    struct Confirm: Codable { let mac: Data }

    public enum Step {
        case send(Data)
        /// Chaves prontas. `code` só existe quando a pessoa precisa conferir.
        case agreed(reply: Data?, code: String?)
        case verified
    }

    private enum Stage { case hello, welcome, reveal, confirm, done }

    private let role: LinkRole
    private let identity: DeviceIdentity
    private let store: PairingStore
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    private let nonce = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    private var stage: Stage
    private var transcript = SHA256()
    private var transcriptHash = Data()
    private var commitment = Data()
    private var master: SymmetricKey?
    public private(set) var peerID = ""
    public private(set) var peerName = ""

    public init(role: LinkRole, identity: DeviceIdentity, store: PairingStore) {
        self.role = role
        self.identity = identity
        self.store = store
        stage = role == .sender ? .welcome : .hello
    }

    /// Primeira mensagem, só do Sender.
    public func start() throws -> Data {
        let commitment = Data(SHA256.hash(data: publicKey + nonce))
        return try record(Hello(version: Wire.version, id: identity.id, name: identity.name, commitment: commitment))
    }

    public func receive(_ data: Data) throws -> Step {
        switch stage {
        case .hello:
            let hello = try JSONDecoder().decode(Hello.self, from: data)
            absorb(data)
            try setPeer(version: hello.version, id: hello.id, name: hello.name)
            commitment = hello.commitment
            stage = .reveal
            return .send(try record(Welcome(version: Wire.version, id: identity.id, name: identity.name,
                                            publicKey: publicKey, nonce: nonce, knowsPeer: store.secret(for: peerID) != nil)))
        case .welcome:
            let welcome = try JSONDecoder().decode(Welcome.self, from: data)
            absorb(data)
            try setPeer(version: welcome.version, id: welcome.id, name: welcome.name)
            let known = store.secret(for: peerID) != nil
            let reply = try record(Reveal(publicKey: publicKey, nonce: nonce, knowsPeer: known))
            return .agreed(reply: reply, code: try agree(with: welcome.publicKey, paired: known && welcome.knowsPeer))
        case .reveal:
            let reveal = try JSONDecoder().decode(Reveal.self, from: data)
            absorb(data)
            guard Data(SHA256.hash(data: reveal.publicKey + reveal.nonce)) == commitment else {
                throw WireError("chave diferente da anunciada")
            }
            let known = store.secret(for: peerID) != nil
            return .agreed(reply: nil, code: try agree(with: reveal.publicKey, paired: known && reveal.knowsPeer))
        case .confirm:
            let confirm = try JSONDecoder().decode(Confirm.self, from: data)
            guard HMAC<SHA256>.isValidAuthenticationCode(
                confirm.mac, authenticating: transcriptHash, using: try subkey(role == .sender ? "confirm-r" : "confirm-s")) else {
                throw WireError("a identidade do outro Mac não confere")
            }
            stage = .done
            return .verified
        case .done:
            throw WireError("mensagem fora de hora")
        }
    }

    /// Enviar quando este lado aceita (automático se já pareado; após a pessoa confirmar o código, se não).
    public func confirmation() throws -> Data {
        let mac = HMAC<SHA256>.authenticationCode(
            for: transcriptHash, using: try subkey(role == .sender ? "confirm-s" : "confirm-r"))
        return try JSONEncoder().encode(Confirm(mac: Data(mac)))
    }

    public func savePairing() throws {
        store.save(secret: try subkey("pairing").withUnsafeBytes { Data($0) }, for: peerID, name: peerName)
    }

    public func keys() throws -> SessionKeys {
        let out = role == .sender ? "s" : "r", into = role == .sender ? "r" : "s"
        let session = try subkey("session").withUnsafeBytes { $0.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        return SessionKeys(session: session,
                           controlOut: try subkey("control-" + out), controlIn: try subkey("control-" + into),
                           videoOut: try subkey("video-" + out), videoIn: try subkey("video-" + into))
    }

    private var publicKey: Data { privateKey.publicKey.rawRepresentation }

    private func setPeer(version: UInt8, id: String, name: String) throws {
        guard version == Wire.version else { throw WireError("versões diferentes do MonitorLink; atualize os dois Macs") }
        guard (1...64).contains(id.count), id != identity.id else { throw WireError("identificação inválida") }
        peerID = id
        peerName = String(name.prefix(60))
    }

    private func record<T: Encodable>(_ message: T) throws -> Data {
        let data = try JSONEncoder().encode(message)
        absorb(data)
        return data
    }

    private func absorb(_ data: Data) {
        var length = Data()
        length.put(UInt32(data.count))
        transcript.update(data: length)
        transcript.update(data: data)
    }

    private func agree(with key: Data, paired: Bool) throws -> String? {
        transcriptHash = Data(transcript.finalize())
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: key))
        let secret = paired ? store.secret(for: peerID) ?? Data() : Data()
        master = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcriptHash,
                                                sharedInfo: Data("MonitorLink 1".utf8) + secret, outputByteCount: 32)
        stage = .confirm
        guard !paired else { return nil }
        let number = try subkey("code").withUnsafeBytes { $0.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        return String(format: "%06d", Int(number % 1_000_000))
    }

    private func subkey(_ label: String) throws -> SymmetricKey {
        guard let master = master else { throw WireError("chaves ainda não combinadas") }
        return SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8), using: master)))
    }
}
