import CoreGraphics
import CoreVideo
import Foundation
import MonitorLinkShared
import Network

/// Uma conexão com o iMac: aperto de mão, captura, codificação e envio.
/// Os avisos chegam na fila principal.
public final class SenderSession: @unchecked Sendable {
    public var onPairing: (String, String, @escaping (Bool) -> Void) -> Void = { _, _, _ in }
    /// O iMac está pronto para receber vídeo.
    public var onReady: (String) -> Void = { _ in }
    public var onStats: (StreamStats) -> Void = { _ in }
    public var onClosed: (String?) -> Void = { _ in }

    private let queue = DispatchQueue(label: "monitorlink.sender", qos: .userInteractive)
    private let link: PeerLink
    private let maximumBitrate: Double
    private var keys: SessionKeys?
    private var transmitter: VideoTransmitter?
    private var encoder: VideoEncoder?
    private var capturer: ScreenCapturer?
    private var refresher: DispatchSourceTimer?
    private var isClosed = false

    private var latest: CVPixelBuffer?
    private var latestTime: UInt64 = 0
    private var lastEncode: UInt64 = 0
    private var refinements = 0
    private var wantsKeyframe = true
    private var lastKeyframe: UInt64 = 0
    private var latestWasSkipped = false

    public init(endpoint: NWEndpoint, identity: DeviceIdentity, store: PairingStore, maximumBitrate: Double) {
        self.maximumBitrate = maximumBitrate
        link = PeerLink(connection: NWConnection(to: endpoint, using: PeerLink.parameters()),
                        role: .sender, identity: identity, store: store, queue: queue)
    }

    public func start() {
        queue.async { [self] in
            link.onPairing = { [weak self] name, code, answer in
                DispatchQueue.main.async { self?.onPairing(name, code, answer) }
            }
            link.onReady = { [weak self] in self?.keys = $0 }
            link.onMessage = { [weak self] in self?.handle($0) }
            link.onClosed = { [weak self] in self?.finish($0) }
            link.start()
        }
    }

    public func stop() { queue.async { self.link.close() } }

    public func setSimulatedLoss(_ value: Double) { queue.async { self.transmitter?.simulatedLoss = value } }

    public func setMaximumBitrate(_ value: Double) { queue.async { self.transmitter?.setMaximumBitrate(value) } }

    /// Começa a transmitir a tela indicada, no tamanho dela.
    public func stream(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int) async throws {
        try queue.sync {
            guard !isClosed, let transmitter else { throw WireError("a conexão caiu") }
            encoder = try H264Encoder(width: width, height: height, fps: fps, bitrate: transmitter.bitrate) { [weak self] result in
                self?.queue.async {
                    switch result {
                    case .success(let frame): self?.transmitter?.send(frame)
                    case .failure: self?.wantsKeyframe = true
                    }
                }
            }
            link.send(.stream(width: width, height: height, fps: fps))
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
            timer.setEventHandler { [weak self] in self?.refresh() }
            timer.resume()
            refresher = timer
        }
        let capturer = ScreenCapturer(queue: queue, onFrame: { [weak self] in self?.captured($0, $1) },
                                      onStop: { [weak self] in self?.link.close($0) })
        try await capturer.start(displayID: displayID, width: width, height: height, fps: fps)
        queue.sync {
            if isClosed { capturer.stop() } else { self.capturer = capturer }
        }
    }

    private func handle(_ message: ControlMessage) {
        guard case .ready(let port) = message, transmitter == nil, let keys, port != 0,
              case .hostPort(let host, _)? = link.connection.currentPath?.remoteEndpoint else { return }
        let transmitter = VideoTransmitter(host: host, port: port, keys: keys, maximumBitrate: maximumBitrate, queue: queue)
        transmitter.onKeyframeNeeded = { [weak self] in
            // O pedido se repete até o keyframe chegar; não gerar outro com um a caminho.
            guard let self, monotonicMicros() - self.lastKeyframe > 700_000 else { return }
            self.wantsKeyframe = true
        }
        transmitter.onBitrate = { [weak self] in self?.encoder?.setBitrate($0) }
        transmitter.onStats = { [weak self] stats in DispatchQueue.main.async { self?.onStats(stats) } }
        transmitter.onFailure = { [weak self] in self?.link.close($0) }
        transmitter.start()
        self.transmitter = transmitter
        let name = link.peerName
        DispatchQueue.main.async { self.onReady(name) }
    }

    private func captured(_ buffer: CVPixelBuffer, _ time: UInt64) {
        latest = buffer
        latestTime = time
        refinements = 0
        encodeLatest(time)
    }

    private func encodeLatest(_ time: UInt64) {
        guard let latest, let transmitter, let encoder else { return }
        // Fila cheia: pular antes de codificar não quebra a sequência do H.264.
        latestWasSkipped = transmitter.backlog > 0.1 && !wantsKeyframe
        guard !latestWasSkipped else { return }
        let now = monotonicMicros()
        if wantsKeyframe { lastKeyframe = now }
        encoder.encode(latest, timestamp: time, forceKeyframe: wantsKeyframe)
        wantsKeyframe = false
        lastEncode = now
    }

    /// Com a tela parada, o macOS não manda quadros novos. Recodifica o último para o texto terminar
    /// nítido, para enviar o que foi pulado e para atender pedidos de keyframe.
    private func refresh() {
        guard latest != nil else { return }
        let idle = monotonicMicros() - lastEncode
        if wantsKeyframe || latestWasSkipped {
            encodeLatest(latestTime)
        } else if idle > 90_000, refinements < 12 {
            refinements += 1
            encodeLatest(latestTime)
        }
    }

    private func finish(_ reason: String?) {
        guard !isClosed else { return }
        isClosed = true
        refresher?.cancel()
        capturer?.stop()
        encoder?.invalidate()
        transmitter?.stop()
        capturer = nil
        encoder = nil
        transmitter = nil
        latest = nil
        DispatchQueue.main.async { self.onClosed(reason) }
    }
}
