import Foundation

/// Um pedaço de um quadro codificado.
public struct VideoFragment {
    static let headerSize = 17
    public static let maxData = Wire.maxPayload - headerSize
    /// Limite de sanidade: quadros de até ~4,6 MB.
    static let maxCount = 4000

    public let frame: UInt32
    public let index: UInt16
    public let count: UInt16
    public let isKeyframe: Bool
    public let timestamp: UInt64
    public let data: Data

    public static func split(frame: UInt32, isKeyframe: Bool, timestamp: UInt64, data: Data) -> [Data] {
        let count = (data.count + maxData - 1) / maxData
        guard count > 0, count <= maxCount else { return [] }
        return (0..<count).map { index in
            var out = Data(capacity: Wire.maxPayload)
            out.put(frame)
            out.put(UInt16(index))
            out.put(UInt16(count))
            out.put(UInt8(isKeyframe ? 1 : 0))
            out.put(timestamp)
            let start = data.startIndex + index * maxData
            out.append(data[start..<min(start + maxData, data.endIndex)])
            return out
        }
    }

    public init(_ payload: Data) throws {
        var reader = ByteReader(payload)
        frame = try reader.get(UInt32.self)
        index = try reader.get(UInt16.self)
        count = try reader.get(UInt16.self)
        isKeyframe = try reader.get(UInt8.self) & 1 == 1
        timestamp = try reader.get(UInt64.self)
        data = reader.rest()
        guard count > 0, count <= Self.maxCount, index < count, !data.isEmpty else { throw WireError("fragmento inválido") }
    }
}

/// Sender → Receiver, ~10×/s: mede ida e volta e revela quadros perdidos no fim de uma sequência.
public struct Heartbeat {
    public let time: UInt64
    /// 0 = nenhum quadro enviado ainda (a numeração começa em 1).
    public let lastFrame: UInt32

    public init(time: UInt64, lastFrame: UInt32) {
        self.time = time
        self.lastFrame = lastFrame
    }

    public init(_ payload: Data) throws {
        var reader = ByteReader(payload)
        time = try reader.get(UInt64.self)
        lastFrame = try reader.get(UInt32.self)
    }

    public func encoded() -> Data {
        var out = Data()
        out.put(time)
        out.put(lastFrame)
        return out
    }
}

/// Receiver → Sender. Contadores são acumulados: perder um relatório não perde informação.
public struct Feedback {
    public struct Missing: Equatable {
        public let frame: UInt32
        /// Vazio = o quadro inteiro.
        public let indexes: [UInt16]
        public init(frame: UInt32, indexes: [UInt16]) {
            self.frame = frame
            self.indexes = indexes
        }
    }

    public var echoedTime: UInt64 = 0
    public var echoHold: UInt32 = 0
    public var highestPacket: UInt64 = 0
    public var receivedPackets: UInt32 = 0
    public var needsKeyframe = false
    public var shownFrames: UInt32 = 0
    public var shownTimestamp: UInt64 = 0
    public var shownHold: UInt32 = 0
    public var missing: [Missing] = []

    public init() {}

    public init(_ payload: Data) throws {
        var reader = ByteReader(payload)
        echoedTime = try reader.get(UInt64.self)
        echoHold = try reader.get(UInt32.self)
        highestPacket = try reader.get(UInt64.self)
        receivedPackets = try reader.get(UInt32.self)
        needsKeyframe = try reader.get(UInt8.self) == 1
        shownFrames = try reader.get(UInt32.self)
        shownTimestamp = try reader.get(UInt64.self)
        shownHold = try reader.get(UInt32.self)
        while reader.remaining > 0 {
            let frame = try reader.get(UInt32.self)
            let count = try reader.get(UInt16.self)
            missing.append(Missing(frame: frame, indexes: try (0..<count).map { _ in try reader.get(UInt16.self) }))
        }
    }

    /// Corta a lista de faltantes no tamanho do pacote; o resto vai no próximo relatório.
    public func encoded() -> Data {
        var out = Data()
        out.put(echoedTime)
        out.put(echoHold)
        out.put(highestPacket)
        out.put(receivedPackets)
        out.put(UInt8(needsKeyframe ? 1 : 0))
        out.put(shownFrames)
        out.put(shownTimestamp)
        out.put(shownHold)
        for item in missing {
            let room = (Wire.maxPayload - out.count - 6) / 2
            guard room > 0 else { break }
            let indexes = item.indexes.prefix(room)
            out.put(item.frame)
            out.put(UInt16(indexes.count))
            indexes.forEach { out.put($0) }
        }
        return out
    }
}

/// Canal confiável (TCP), sempre cifrado depois do aperto de mão.
public enum ControlMessage: Codable, Equatable {
    case ready(udpPort: UInt16)
    case stream(width: Int, height: Int, fps: Int)
    case keepAlive
    case bye
}
