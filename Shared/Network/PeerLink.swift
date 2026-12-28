import CryptoKit
import Foundation
import Network

/// Conexão de controle entre os dois Macs: aperto de mão e, depois, mensagens cifradas.
/// Tudo acontece em `queue`, inclusive os avisos.
public final class PeerLink {
    public var onPairing: (String, String, @escaping (Bool) -> Void) -> Void = { _, _, _ in }
    public var onReady: (SessionKeys) -> Void = { _ in }
    public var onMessage: (ControlMessage) -> Void = { _ in }
    /// `nil` = encerramento normal.
    public var onClosed: (String?) -> Void = { _ in }

    public let connection: NWConnection
    public var peerName: String { handshake.peerName }

    private static let maxMessage = 16_384
    private let queue: DispatchQueue
    private let handshake: Handshake
    private let role: LinkRole
    private var keys: SessionKeys?
    private var sentCount: UInt64 = 1, receivedCount: UInt64 = 1
    private var isClosed = false, isPairing = false
    private var acceptedHere = false, verifiedPeer = false
    private var timer: DispatchSourceTimer?
    private var lastHeard = monotonicMicros()
    private var lastSent = monotonicMicros()

    public static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 8
        return NWParameters(tls: nil, tcp: tcp)
    }

    public init(connection: NWConnection, role: LinkRole, identity: DeviceIdentity, store: PairingStore, queue: DispatchQueue) {
        self.connection = connection
        self.role = role
        self.queue = queue
        handshake = Handshake(role: role, identity: identity, store: store)
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard let self = self, self.role == .sender else { return }
                self.attempt { self.write(try self.handshake.start()) }
            case .failed(let error), .waiting(let error): self?.close("sem conexão (\(error.localizedDescription))")
            default: break
            }
        }
        connection.start(queue: queue)
        readLength()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    public func send(_ message: ControlMessage) {
        guard !isClosed, let keys = keys, let body = try? JSONEncoder().encode(message),
              let nonce = try? packetNonce(sentCount),
              let box = try? AES.GCM.seal(body, using: keys.controlOut, nonce: nonce) else { return }
        sentCount += 1
        write(box.ciphertext + box.tag)
    }

    public func close(_ reason: String? = nil) {
        guard !isClosed else { return }
        if reason == nil { send(.bye) }
        isClosed = true
        timer?.cancel()
        // Dá tempo de a despedida sair.
        queue.asyncAfter(deadline: .now() + 0.2) { [connection] in connection.cancel() }
        onClosed(reason)
    }

    private func tick() {
        let now = monotonicMicros()
        let silence = Double(now - lastHeard) / 1e6
        if keys != nil {
            if now - lastSent > 2_000_000 { send(.keepAlive) }
            // Folga para as pausas longas do Wi-Fi.
            if silence > 10 { close("o outro Mac parou de responder") }
        } else if silence > (isPairing ? 120 : 10) {
            close(isPairing ? "pareamento não confirmado a tempo" : "o outro Mac não respondeu")
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { close("\(error)") }
    }

    private func write(_ body: Data) {
        var data = Data()
        data.put(UInt32(body.count))
        data.append(body)
        lastSent = monotonicMicros()
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func readLength() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, _, error in
            guard let self = self, !self.isClosed else { return }
            guard let data = data, error == nil, var reader = Optional(ByteReader(data)),
                  let length = try? reader.get(UInt32.self) else { return self.close("a conexão caiu") }
            guard length > 0, length <= Self.maxMessage else { return self.close("mensagem inválida") }
            self.readBody(Int(length))
        }
    }

    private func readBody(_ length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self = self, !self.isClosed else { return }
            guard let data = data, data.count == length, error == nil else { return self.close("a conexão caiu") }
            self.lastHeard = monotonicMicros()
            self.attempt { try self.handle(data) }
            if !self.isClosed { self.readLength() }
        }
    }

    private func handle(_ data: Data) throws {
        guard let keys = keys else { return try handleHandshake(data) }
        guard data.count > 16 else { throw WireError("mensagem inválida") }
        let box = try AES.GCM.SealedBox(nonce: packetNonce(receivedCount), ciphertext: data.dropLast(16), tag: data.suffix(16))
        guard let body = try? AES.GCM.open(box, using: keys.controlIn) else { throw WireError("mensagem adulterada") }
        receivedCount += 1
        // Mensagens de versões futuras são ignoradas.
        guard let message = try? JSONDecoder().decode(ControlMessage.self, from: body) else { return }
        if message == .bye { isClosed = true; timer?.cancel(); connection.cancel(); onClosed(nil); return }
        if message != .keepAlive { onMessage(message) }
    }

    private func handleHandshake(_ data: Data) throws {
        switch try handshake.receive(data) {
        case .send(let reply): write(reply)
        case .agreed(let reply, let code):
            if let reply = reply { write(reply) }
            guard let code = code else { return try accept() }
            isPairing = true
            onPairing(handshake.peerName, code) { [weak self] accepted in
                self?.queue.async {
                    guard let self = self, !self.isClosed, !self.acceptedHere else { return }
                    if accepted { self.attempt { try self.accept() } } else { self.close("pareamento recusado") }
                }
            }
        case .verified:
            verifiedPeer = true
            try finishIfPossible()
        }
    }

    private func accept() throws {
        acceptedHere = true
        write(try handshake.confirmation())
        try finishIfPossible()
    }

    private func finishIfPossible() throws {
        guard acceptedHere, verifiedPeer, keys == nil else { return }
        if isPairing { try handshake.savePairing() }
        let ready = try handshake.keys()
        keys = ready
        lastHeard = monotonicMicros() // o tempo que a pessoa levou no código não conta como silêncio
        onReady(ready)
    }
}
