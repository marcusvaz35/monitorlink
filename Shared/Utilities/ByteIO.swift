import Dispatch
import Foundation

public struct WireError: Error, CustomStringConvertible {
    public let description: String
    public init(_ text: String) { description = text }
}

public extension Data {
    /// Acrescenta em ordem de rede (big-endian).
    mutating func put<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

/// Leitura com limites conferidos: dados truncados viram erro, nunca leitura inválida.
public struct ByteReader {
    private let bytes: Data
    private var offset: Int

    public init(_ data: Data) {
        bytes = data
        offset = data.startIndex
    }

    public var remaining: Int { bytes.endIndex - offset }

    public mutating func get<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        guard remaining >= size else { throw WireError("dados truncados") }
        var value: UInt64 = 0
        for _ in 0..<size {
            value = value << 8 | UInt64(bytes[offset])
            offset += 1
        }
        return T(truncatingIfNeeded: value)
    }

    public mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, remaining >= count else { throw WireError("dados truncados") }
        defer { offset += count }
        return Data(bytes[offset..<offset + count])
    }

    public mutating func rest() -> Data {
        defer { offset = bytes.endIndex }
        return Data(bytes[offset...])
    }
}

/// Relógio monotônico em microssegundos. Só vale para comparar no mesmo Mac.
public func monotonicMicros() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1000 }
