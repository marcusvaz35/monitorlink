import AppKit
import Combine
import VirtualDisplayBridge

/// Cria, acompanha e remove o monitor virtual.
@MainActor
public final class VirtualDisplayManager: ObservableObject {
    public enum State: Equatable {
        case off
        case starting
        case active(DisplaySnapshot)
        case failed(String)
    }

    @Published public private(set) var state: State = .off

    public static var isSupported: Bool { MLVirtualDisplay.isAPIAvailable }

    private var display: MLVirtualDisplay?
    /// Muda a cada start/stop; descarta respostas de um monitor já substituído.
    private var generation = 0
    private var observer: AnyCancellable?

    public init() {
        observer = NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
    }

    public func start(resolution: DisplayResolution) async {
        stop()
        state = .starting
        let current = generation

        // Todas as resoluções vão no mesmo monitor, para também poderem ser
        // escolhidas em Ajustes do Sistema > Telas. A primeira é a preferida.
        let ordered = [resolution] + DisplayResolution.allCases.filter { $0 != resolution }
        let created: MLVirtualDisplay
        do {
            created = try MLVirtualDisplay(
                name: "MonitorLink",
                pixelSizes: ordered.map { NSValue(size: $0.pixelSize) },
                refreshRate: 60,
                sizeInMillimeters: CGSize(width: 597, height: 336), // painel de 27"
                serialNumber: 1, // fixo: o macOS lembra a posição da tela
                onTermination: { [weak self] in
                    MainActor.assumeIsolated { self?.systemTerminated(generation: current) }
                })
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        display = created
        let id = created.displayID

        guard await Self.wait(upTo: 8, until: { DisplaySnapshot.onlineDisplays().contains(id) }) else {
            return fail("O macOS não ativou o monitor virtual a tempo.", generation: current)
        }
        guard generation == current else { return }

        if CGDisplayIsInMirrorSet(id) != 0 { Self.disableMirroring(id) }
        // O macOS pode restaurar a última resolução usada em vez da pedida.
        Self.select(resolution, on: id)

        let size = resolution.pixelSize
        let ready = await Self.wait(upTo: 8) {
            guard let s = DisplaySnapshot(displayID: id) else { return false }
            return !s.isMirrored && s.pixelWidth == Int(size.width) && s.pixelHeight == Int(size.height)
        }
        guard generation == current else { return }
        guard ready, let snapshot = DisplaySnapshot(displayID: id) else {
            return fail("O macOS criou o monitor, mas não como tela estendida em \(resolution.label).",
                        generation: current)
        }
        state = .active(snapshot)
    }

    /// Remove o monitor; o macOS devolve as janelas dele para as outras telas.
    public func stop() {
        generation += 1
        display = nil
        state = .off
    }

    private func refresh() {
        guard case .active(let old) = state,
              let new = DisplaySnapshot(displayID: old.displayID), new != old else { return }
        state = .active(new)
    }

    private func systemTerminated(generation: Int) {
        fail("O macOS encerrou o monitor virtual.", generation: generation)
    }

    private func fail(_ message: String, generation: Int) {
        guard generation == self.generation else { return }
        stop()
        state = .failed(message)
    }

    private static func disableMirroring(_ id: CGDirectDisplayID) {
        configure { CGConfigureDisplayMirrorOfDisplay($0, id, kCGNullDirectDisplay) }
    }

    @discardableResult
    public static func select(_ resolution: DisplayResolution, on id: CGDirectDisplayID) -> Bool {
        let size = resolution.pixelSize
        let modes = CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode] ?? []
        guard let mode = modes.first(where: {
            $0.pixelWidth == Int(size.width) && $0.pixelHeight == Int(size.height)
                && $0.width == $0.pixelWidth
        }) else { return false }
        if let now = CGDisplayCopyDisplayMode(id), now.ioDisplayModeID == mode.ioDisplayModeID { return true }
        return configure { CGConfigureDisplayWithDisplayMode($0, id, mode, nil) }
    }

    @discardableResult
    private static func configure(_ change: (CGDisplayConfigRef) -> CGError) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard change(config) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    private static func wait(upTo seconds: Double, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline || Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return true
    }
}
