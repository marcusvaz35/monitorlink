import CryptoKit
import Foundation

public enum Wire {
    /// Muda quando o formato deixa de ser compatível.
    public static let version: UInt8 = 1
    public static let bonjourType = "_monitorlink._tcp"
    /// Tamanho máximo do pacote UDP: cabe em um quadro de rede comum, sem fragmentação IP.
    public static let maxDatagram = 1200
    static let headerSize = 16
    static let tagSize = 16
    public static let maxPayload = maxDatagram - headerSize - tagSize
}

public enum PacketKind: UInt8 {
    case video = 1
    case heartbeat = 2
    case feedback = 3
}

/// Cabeçalho: versão(1) tipo(1) reservado(2) sessão(4) número(8), autenticado mas não cifrado.
/// Uma chave por direção; o número nunca se repete, então serve de nonce do AES-GCM.
public final class PacketSealer {
    private let key: SymmetricKey
    private let session: UInt32
    public private(set) var nextNumber: UInt64 = 1

    public init(key: SymmetricKey, session: UInt32) {
        self.key = key
        self.session = session
    }

    public func seal(_ kind: PacketKind, _ payload: Data) throws -> Data {
        var packet = Data(capacity: Wire.headerSize + payload.count + Wire.tagSize)
        packet.put(Wire.version)
        packet.put(kind.rawValue)
        packet.put(UInt16(0))
        packet.put(session)
        packet.put(nextNumber)
        let box = try AES.GCM.seal(payload, using: key, nonce: try packetNonce(nextNumber), authenticating: packet)
        nextNumber += 1
        packet.append(box.ciphertext)
        packet.append(box.tag)
        return packet
    }
}

public struct PacketOpener {
    public struct Opened {
        public let kind: PacketKind
        public let number: UInt64
        public let payload: Data
    }

    private let key: SymmetricKey
    private let session: UInt32

    public init(key: SymmetricKey, session: UInt32) {
        self.key = key
        self.session = session
    }

    /// `nil` para qualquer pacote que não seja autêntico desta sessão.
    public func open(_ packet: Data) -> Opened? {
        guard packet.count >= Wire.headerSize + Wire.tagSize else { return nil }
        var reader = ByteReader(packet)
        guard (try? reader.get(UInt8.self)) == Wire.version,
              let raw = try? reader.get(UInt8.self), let kind = PacketKind(rawValue: raw),
              (try? reader.get(UInt16.self)) != nil,
              (try? reader.get(UInt32.self)) == session,
              let number = try? reader.get(UInt64.self),
              let body = try? reader.take(reader.remaining - Wire.tagSize),
              let nonce = try? packetNonce(number),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: body, tag: reader.rest()),
              let payload = try? AES.GCM.open(box, using: key, authenticating: packet.prefix(Wire.headerSize))
        else { return nil }
        return Opened(kind: kind, number: number, payload: payload)
    }
}

func packetNonce(_ number: UInt64) throws -> AES.GCM.Nonce {
    var bytes = Data(count: 4)
    bytes.put(number)
    return try AES.GCM.Nonce(data: bytes)
}
