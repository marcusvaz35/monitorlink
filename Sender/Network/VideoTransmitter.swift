import Foundation
import MonitorLinkShared
import Network

public struct StreamStats: Equatable, Sendable {
    public var fps = 0.0
    public var megabits = 0.0
    public var targetMegabits = 0.0
    public var loss = 0.0
    public var roundTripMs = 0.0
    /// Da captura no MacBook até o quadro ser entregue à tela do iMac (estimativa).
    public var latencyMs = 0.0
    public init() {}
}

/// Envia quadros por UDP em ritmo constante, reenvia o que faltou e mede a rede.
/// Tudo acontece em `queue`.
final class VideoTransmitter {
    var onKeyframeNeeded: () -> Void = {}
    var onBitrate: (Double) -> Void = { _ in }
    var onStats: (StreamStats) -> Void = { _ in }
    var onFailure: (String) -> Void = { _ in }
    /// Só para testes: descarta uma fração dos pacotes.
    var simulatedLoss = 0.0

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let sealer: PacketSealer
    private let opener: PacketOpener
    private var rate: RateController

    private var pending: [Data] = []
    private var pendingHead = 0
    private var urgent: [Data] = []
    private var history: [UInt32: [Data]] = [:]
    private var historyBytes = 0
    private var frame: UInt32 = 0

    private var pacer: DispatchSourceTimer?
    private var budget = 0.0
    private var lastTick = monotonicMicros()
    private var lastHeartbeat: UInt64 = 0

    private var sentBytes = 0
    private var window = (start: monotonicMicros(), bytes: 0, highest: UInt64(0), received: UInt32(0), shown: UInt32(0))
    private var last = Feedback()
    private var roundTrip = 0.02
    private var latency = 0.0

    init(host: NWEndpoint.Host, port: UInt16, keys: SessionKeys, maximumBitrate: Double, queue: DispatchQueue) {
        self.queue = queue
        sealer = PacketSealer(key: keys.videoOut, session: keys.session)
        opener = PacketOpener(key: keys.videoIn, session: keys.session)
        // Abaixo de 5 Mbps o texto borra; em rede ruim é melhor perder quadros do que nitidez.
        rate = RateController(start: min(15_000_000, maximumBitrate), minimum: 5_000_000, maximum: maximumBitrate)
        let parameters = NWParameters.udp
        parameters.serviceClass = .interactiveVideo // prioridade de vídeo no Wi-Fi
        connection = NWConnection(host: host, port: NWEndpoint.Port(rawValue: port)!, using: parameters)
    }

    var bitrate: Double { rate.bitrate }

    /// Segundos de vídeo ainda na fila. Se cresce, é melhor pular quadros do que acumular atraso.
    var backlog: Double {
        Double((pending.count - pendingHead + urgent.count) * Wire.maxDatagram * 8) / paceRate
    }

    /// Acima do bitrate, para um quadro sair antes do próximo, mas sem rajada.
    private var paceRate: Double { rate.bitrate * 1.6 }

    func setMaximumBitrate(_ value: Double) {
        rate.maximum = value
        onBitrate(rate.bitrate)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.onFailure("rede: \(error.localizedDescription)") }
        }
        connection.start(queue: queue)
        receive()
        let pacer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        pacer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .microseconds(300))
        pacer.setEventHandler { [weak self] in self?.tick() }
        pacer.resume()
        self.pacer = pacer
    }

    func stop() {
        pacer?.cancel()
        pacer = nil
        connection.cancel()
    }

    func send(_ encoded: EncodedFrame) {
        frame += 1
        let parts = VideoFragment.split(frame: frame, isKeyframe: encoded.isKeyframe, timestamp: encoded.timestamp, data: encoded.payload)
        if encoded.isKeyframe {
            // Um keyframe dispensa tudo que ainda não saiu.
            pending.removeAll(keepingCapacity: true)
            pendingHead = 0
            urgent.removeAll()
        }
        pending.append(contentsOf: parts)
        history[frame] = parts
        historyBytes += encoded.payload.count
        var oldest = frame &- UInt32(min(Int(frame) - 1, 240))
        while historyBytes > 12_000_000 || history.count > 180, oldest < frame {
            if let removed = history.removeValue(forKey: oldest) { historyBytes -= removed.reduce(0) { $0 + $1.count } }
            oldest += 1
        }
    }

    private func tick() {
        let now = monotonicMicros()
        let elapsed = min(Double(now - lastTick) / 1e6, 0.02)
        lastTick = now
        budget = min(budget + elapsed * paceRate / 8, max(paceRate / 8 * 0.01, 2500))
        connection.batch {
            if now - lastHeartbeat > 100_000 {
                lastHeartbeat = now
                // Enquanto há fila, os quadros ainda não enviados não contam como perdidos.
                let queued = pendingHead < pending.count ? (try? VideoFragment(pending[pendingHead]))?.frame : nil
                transmit(.heartbeat, Heartbeat(time: now, lastFrame: queued.map { $0 - 1 } ?? frame).encoded())
            }
            while budget > 0 {
                if !urgent.isEmpty {
                    transmit(.video, urgent.removeFirst())
                } else if pendingHead < pending.count {
                    transmit(.video, pending[pendingHead])
                    pendingHead += 1
                } else { break }
            }
        }
        if pendingHead == pending.count, pendingHead > 0 {
            pending.removeAll(keepingCapacity: true)
            pendingHead = 0
        }
        if now - window.start >= 500_000 { measure(now) }
    }

    private func transmit(_ kind: PacketKind, _ payload: Data) {
        guard let packet = try? sealer.seal(kind, payload) else { return }
        budget -= Double(packet.count)
        sentBytes += packet.count
        if simulatedLoss > 0, Double.random(in: 0..<1) < simulatedLoss { return }
        connection.send(content: packet, completion: .idempotent)
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            if let data, let packet = self.opener.open(data), packet.kind == .feedback, let feedback = try? Feedback(packet.payload) {
                self.handle(feedback)
            }
            self.receive()
        }
    }

    private func handle(_ feedback: Feedback) {
        let now = monotonicMicros()
        // Relatório atrasado: os contadores só crescem.
        if feedback.highestPacket >= last.highestPacket, feedback.echoedTime >= last.echoedTime {
            if feedback.echoedTime > last.echoedTime, feedback.echoedTime <= now {
                let sample = Double(now - feedback.echoedTime) / 1e6 - Double(feedback.echoHold) / 1e6
                if sample >= 0 { roundTrip += (sample - roundTrip) * 0.2 }
            }
            if feedback.shownTimestamp > last.shownTimestamp, feedback.shownTimestamp <= now {
                let sample = Double(now - feedback.shownTimestamp) / 1e6 - Double(feedback.shownHold) / 1e6 - roundTrip / 2
                latency = latency == 0 ? max(0, sample) : latency + (max(0, sample) - latency) * 0.3
            }
            last = feedback
        }
        if feedback.needsKeyframe { onKeyframeNeeded() }
        for item in feedback.missing {
            guard let parts = history[item.frame], urgent.count < 2000 else { continue }
            if item.indexes.isEmpty { urgent.append(contentsOf: parts) } else {
                item.indexes.forEach { if Int($0) < parts.count { urgent.append(parts[Int($0)]) } }
            }
        }
    }

    private func measure(_ now: UInt64) {
        let seconds = Double(now - window.start) / 1e6
        let expected = last.highestPacket - window.highest
        let received = last.receivedPackets &- window.received
        // Poucos pacotes não dizem nada sobre a rede.
        let loss = expected >= 20 ? max(0, 1 - Double(received) / Double(expected)) : 0
        let sending = Double(sentBytes - window.bytes) * 8 / seconds
        let before = rate.bitrate
        rate.update(loss: loss, roundTrip: roundTrip, sending: sending, now: Double(now) / 1e6)
        if rate.bitrate != before { onBitrate(rate.bitrate) }

        var stats = StreamStats()
        stats.fps = Double(last.shownFrames &- window.shown) / seconds
        stats.megabits = sending / 1e6
        stats.targetMegabits = rate.bitrate / 1e6
        stats.loss = loss
        stats.roundTripMs = roundTrip * 1000
        stats.latencyMs = latency * 1000
        onStats(stats)
        window = (now, sentBytes, last.highestPacket, last.receivedPackets, last.shownFrames)
    }
}
