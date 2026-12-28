import AppKit
import Combine
import MonitorLinkShared
import SenderCore
import VirtualDisplay

/// Junta busca, conexão, tela virtual e transmissão em um único estado para a interface.
@MainActor
final class LinkModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting(String)
        case pairing(name: String, code: String)
        case preparing(String)
        case streaming(String)
        case reconnecting(String)
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var receivers: [FoundReceiver] = []
    @Published private(set) var stats: StreamStats?
    @Published private(set) var problem: String?
    @Published private(set) var needsScreenPermission = false

    let displays = VirtualDisplayManager()
    private let store = PairingStore(app: "sender")
    private let identity = DeviceIdentity.current()
    private let browser = ReceiverBrowser()
    private var session: SenderSession?
    private var target: FoundReceiver?
    private var answerPairing: ((Bool) -> Void)?
    private var retry: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var streamedSize: CGSize?
    private var observers: Set<AnyCancellable> = []

    init() {
        Settings.register()
        browser.onChange = { [weak self] found in MainActor.assumeIsolated { self?.receivers = found } }
        browser.onProblem = { [weak self] text in MainActor.assumeIsolated { if let text { self?.problem = text } } }
        browser.start()
        displays.$state.receive(on: RunLoop.main).sink { [weak self] state in
            MainActor.assumeIsolated { self?.displayChanged(state) }
        }.store(in: &observers)
        displays.objectWillChange.sink { [weak self] in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }.store(in: &observers)
    }

    func connect(_ receiver: FoundReceiver) {
        problem = nil
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            needsScreenPermission = true
            return
        }
        needsScreenPermission = false
        target = receiver
        open(receiver, phase: .connecting(receiver.name))
    }

    func disconnect() {
        target = nil
        retry?.cancel()
        close()
        displays.stop()
        phase = .idle
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    func answer(_ accepted: Bool) {
        answerPairing?(accepted)
        answerPairing = nil
        if accepted, let target { phase = .connecting(target.name) }
    }

    func applyBitrateLimit() { session?.setMaximumBitrate(Settings.maximumBitrate) }

    func openScreenPermission() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    /// Refaz a transmissão com a resolução ou os FPS novos.
    func restart() {
        guard let target, session != nil else { return }
        displays.stop()
        open(target, phase: .reconnecting(target.name))
    }

    private func close() {
        session?.onClosed = { _ in }
        session?.stop()
        session = nil
        stats = nil
        streamedSize = nil
        answerPairing = nil
    }

    private func open(_ receiver: FoundReceiver, phase: Phase) {
        retry?.cancel()
        close()
        self.phase = phase
        let new = SenderSession(endpoint: receiver.endpoint, identity: identity, store: store, maximumBitrate: Settings.maximumBitrate)
        session = new
        // Todos os avisos chegam na fila principal; os de uma sessão já trocada são ignorados.
        func current(_ work: @escaping @MainActor (LinkModel) -> Void) {
            MainActor.assumeIsolated { if session === new { work(self) } }
        }
        new.onPairing = { name, code, answer in
            current { $0.answerPairing = answer; $0.phase = .pairing(name: name, code: code) }
        }
        new.onReady = { name in current { model in Task { await model.stream(new, name) } } }
        new.onStats = { stats in current { $0.stats = stats } }
        new.onClosed = { reason in current { $0.closed(reason) } }
        new.start()
    }

    private func stream(_ session: SenderSession, _ name: String) async {
        phase = .preparing(name)
        if case .active = displays.state {} else { await displays.start(resolution: Settings.resolution) }
        guard self.session === session else { return }
        guard case .active(let display) = displays.state else {
            if case .failed(let message) = displays.state { problem = message }
            return disconnect()
        }
        do {
            let size = CGSize(width: display.pixelWidth, height: display.pixelHeight)
            streamedSize = size
            try await session.stream(displayID: display.displayID, width: display.pixelWidth, height: display.pixelHeight, fps: Settings.fps)
            guard self.session === session else { return }
            phase = .streaming(name)
            problem = nil
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Transmitindo a tela")
            }
        } catch {
            guard self.session === session else { return }
            problem = "\(error)"
            disconnect()
        }
    }

    private func closed(_ reason: String?) {
        close()
        // Encerrado no iMac, ou nunca chegou a transmitir: não insistir.
        guard let reason, let target, activity != nil else {
            if let reason { problem = "Não conectou: \(reason)." }
            return disconnect()
        }
        // A tela virtual continua: as janelas ficam onde estão enquanto a rede volta.
        problem = "Conexão perdida: \(reason)."
        phase = .reconnecting(target.name)
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, self.target != nil else { return }
            self.open(target, phase: .reconnecting(target.name))
        }
    }

    private func displayChanged(_ state: VirtualDisplayManager.State) {
        guard let streamedSize, session != nil else { return }
        switch state {
        case .active(let display):
            // Resolução trocada em Ajustes do Sistema: recomeça no tamanho novo.
            if CGSize(width: display.pixelWidth, height: display.pixelHeight) != streamedSize, let target {
                open(target, phase: .reconnecting(target.name))
            }
        case .failed(let message):
            problem = message
            disconnect()
        case .off, .starting: break
        }
    }
}

enum Settings {
    static let bitrateOptions = [10, 15, 25, 35, 45, 60]

    static func register() {
        UserDefaults.standard.register(defaults: ["resolution": DisplayResolution.quadHD.rawValue, "fps": 30, "maximumMegabits": 25])
    }
    static var resolution: DisplayResolution { DisplayResolution(rawValue: UserDefaults.standard.string(forKey: "resolution") ?? "") ?? .quadHD }
    static var fps: Int { UserDefaults.standard.integer(forKey: "fps") == 60 ? 60 : 30 }
    static var maximumBitrate: Double { Double(max(5, UserDefaults.standard.integer(forKey: "maximumMegabits"))) * 1_000_000 }
}
