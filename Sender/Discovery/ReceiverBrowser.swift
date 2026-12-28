import Foundation
import MonitorLinkShared
import Network

public struct FoundReceiver: Identifiable, Hashable, Sendable {
    public let name: String
    public let endpoint: NWEndpoint
    public var id: String { name }
}

/// Procura iMacs com o MonitorLink Receiver aberto na rede local. Os avisos chegam na fila principal.
public final class ReceiverBrowser {
    public var onChange: ([FoundReceiver]) -> Void = { _ in }
    public var onProblem: (String?) -> Void = { _ in }
    private var browser: NWBrowser?

    public init() {}

    public func start() {
        let browser = NWBrowser(for: .bonjour(type: Wire.bonjourType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> FoundReceiver? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                return FoundReceiver(name: name, endpoint: result.endpoint)
            }
            self?.onChange(Array(Set(found)).sorted { $0.name < $1.name })
        }
        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.onProblem(nil)
            case .waiting, .failed:
                self?.onProblem("Busca bloqueada. Libere o MonitorLink em Ajustes > Privacidade e Segurança > Rede Local.")
            default: break
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }
}
