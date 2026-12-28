import CoreVideo
import Foundation
import MonitorLinkShared
import Network

/// Anuncia este Mac, aceita um MacBook por vez e entrega imagens prontas para a tela.
public final class ReceiverService {
    public enum State {
        case starting
        case waiting
        case pairing(name: String, code: String, answer: (Bool) -> Void)
        case connected(name: String)
        case failed(String)
    }

    /// Fila principal.
    public var onState: (State) -> Void = { _ in }
    /// Fila interna: um quadro novo e o carimbo de tempo dele. Avise `shown` quando for para a tela.
    public var onFrame: (CVPixelBuffer, UInt64) -> Void = { _, _ in }
    /// Fila principal: por que a última conexão terminou (`nil` = normal).
    public var onDisconnect: (String?) -> Void = { _ in }

    private let queue = DispatchQueue(label: "monitorlink.receiver", qos: .userInteractive)
    private let identity: DeviceIdentity
    private let store: PairingStore
    private var control: NWListener?
    private var video: NWListener?
    private var candidate: PeerLink?
    private var link: PeerLink?
    private var stream: VideoStream?
    private var timer: DispatchSourceTimer?

    public init(identity: DeviceIdentity, store: PairingStore) {
        self.identity = identity
        self.store = store
    }

    public func start() { queue.async { self.listen() } }

    public func disconnect() { queue.async { self.link?.close(); self.candidate?.close("cancelado") } }

    public func shown(_ timestamp: UInt64) { queue.async { self.stream?.shown(timestamp) } }

    private func report(_ state: State) { DispatchQueue.main.async { self.onState(state) } }

    private func fail(_ error: Error) {
        control?.cancel()
        video?.cancel()
        control = nil
        video = nil
        report(.failed("Rede indisponível. Tentando de novo…"))
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.listen() }
    }

    private func listen() {
        guard control == nil, video == nil else { return }
        do {
            let video = try NWListener(using: .udp)
            video.newConnectionHandler = { [weak self] in self?.adopt($0) }
            let control = try NWListener(using: PeerLink.parameters())
            control.service = NWListener.Service(name: identity.name, type: Wire.bonjourType)
            control.newConnectionHandler = { [weak self] in self?.accept($0) }
            for listener in [video, control] {
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self = self, listener === self.video || listener === self.control else { return }
                    switch state {
                    case .ready where listener === self.control: if self.link == nil { self.report(.waiting) }
                    case .failed(let error): self.fail(error)
                    default: break
                    }
                }
            }
            self.video = video
            self.control = control
            video.start(queue: queue)
            control.start(queue: queue)
        } catch { fail(error) }
        if timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.stream?.poll() }
            timer.resume()
            self.timer = timer
        }
    }

    private func accept(_ connection: NWConnection) {
        // Um pedido por vez. A sessão atual só é trocada depois que o novo Mac se autentica.
        guard candidate == nil else { return connection.cancel() }
        let new = PeerLink(connection: connection, role: .receiver, identity: identity, store: store, queue: queue)
        candidate = new
        new.onPairing = { [weak self] name, code, answer in self?.report(.pairing(name: name, code: code, answer: answer)) }
        new.onReady = { [weak self, weak new] keys in
            guard let self = self, let new = new else { return }
            self.candidate = nil
            let old = self.link
            self.link = new
            old?.close("substituída por uma conexão nova")
            self.stream?.stop()
            self.stream = VideoStream(keys: keys, queue: self.queue) { [weak self] in self?.onFrame($0, $1) }
            self.report(.connected(name: new.peerName))
            new.send(.ready(udpPort: self.video?.port?.rawValue ?? 0))
        }
        new.onClosed = { [weak self, weak new] reason in
            guard let self = self else { return }
            let wasCandidate = self.candidate === new
            if wasCandidate { self.candidate = nil }
            guard wasCandidate || self.link === new else { return }
            if self.link === new {
                self.link = nil
                self.stream?.stop()
                self.stream = nil
            }
            DispatchQueue.main.async { self.onDisconnect(reason) }
            if self.link == nil { self.report(.waiting) } else { self.report(.connected(name: self.link!.peerName)) }
        }
        new.start()
    }

    private func adopt(_ connection: NWConnection) {
        guard let stream = stream else { return connection.cancel() }
        stream.adopt(connection)
    }
}

/// Recebe, remonta e decodifica o vídeo de uma sessão. Tudo na fila do serviço.
private final class VideoStream {
    private let queue: DispatchQueue
    private let opener: PacketOpener
    private let sealer: PacketSealer
    private let deliver: (CVPixelBuffer, UInt64) -> Void
    private let assembler = FrameAssembler()
    private let decoder = VideoDecoder()
    /// Só vira o canal da sessão depois do primeiro pacote autêntico.
    private var connection: NWConnection?
    private var candidates: [NWConnection] = []

    private var feedback = Feedback()
    private var heartbeatAt: UInt64 = 0
    private var shownAt: UInt64 = 0
    private var lastReport: UInt64 = 0

    init(keys: SessionKeys, queue: DispatchQueue, deliver: @escaping (CVPixelBuffer, UInt64) -> Void) {
        self.queue = queue
        self.deliver = deliver
        opener = PacketOpener(key: keys.videoIn, session: keys.session)
        sealer = PacketSealer(key: keys.videoOut, session: keys.session)
    }

    func stop() {
        connection?.cancel()
        candidates.forEach { $0.cancel() }
        candidates = []
        connection = nil
    }

    func adopt(_ new: NWConnection) {
        if candidates.count >= 4 { candidates.removeFirst().cancel() }
        candidates.append(new)
        new.start(queue: queue)
        receive(new)
    }

    private func receive(_ source: NWConnection) {
        source.receiveMessage { [weak self, weak source] data, _, _, error in
            guard let self = self, let source = source else { return }
            guard error == nil else { return source.cancel() }
            if let data = data, let packet = self.opener.open(data) {
                if self.connection !== source {
                    self.connection?.cancel()
                    self.connection = source
                    self.candidates.removeAll { $0 === source }
                }
                self.handle(packet)
            }
            if source === self.connection || self.candidates.contains(where: { $0 === source }) { self.receive(source) }
        }
    }

    private func handle(_ packet: PacketOpener.Opened) {
        let now = monotonicMicros()
        feedback.receivedPackets &+= 1
        feedback.highestPacket = max(feedback.highestPacket, packet.number)
        switch packet.kind {
        case .heartbeat:
            guard let beat = try? Heartbeat(packet.payload), beat.time > feedback.echoedTime else { return }
            feedback.echoedTime = beat.time
            heartbeatAt = now
            assembler.noteSent(upTo: beat.lastFrame, now: Double(now) / 1e6)
        case .video:
            guard let fragment = try? VideoFragment(packet.payload) else { return }
            for frame in assembler.insert(fragment, now: Double(now) / 1e6) {
                do { deliver(try decoder.decode(frame.data), frame.timestamp) } catch {
                    decoder.reset()
                    assembler.restartFromKeyframe()
                    break
                }
            }
        case .feedback: break
        }
    }

    func shown(_ timestamp: UInt64) {
        feedback.shownFrames &+= 1
        feedback.shownTimestamp = max(feedback.shownTimestamp, timestamp)
        shownAt = monotonicMicros()
    }

    func poll() {
        guard let connection = connection else { return }
        let now = monotonicMicros()
        let (missing, needsKeyframe) = assembler.poll(now: Double(now) / 1e6)
        guard !missing.isEmpty || now - lastReport > (needsKeyframe ? 50_000 : 100_000) else { return }
        lastReport = now
        feedback.missing = missing
        feedback.needsKeyframe = needsKeyframe
        feedback.echoHold = UInt32(clamping: now - heartbeatAt)
        feedback.shownHold = UInt32(clamping: now - shownAt)
        guard let packet = try? sealer.seal(.feedback, feedback.encoded()) else { return }
        connection.send(content: packet, completion: .idempotent)
    }
}
