import Foundation

/// Ajusta o bitrate pela perda e pelo atraso medidos. Desce rápido e sobe devagar.
public struct RateController {
    public private(set) var bitrate: Double
    public var maximum: Double { didSet { bitrate = min(bitrate, maximum) } }
    public let minimum: Double
    private let start: Double
    private var lastDecrease = -Double.infinity
    private var lastIncrease = -Double.infinity
    private var lastTrouble = -Double.infinity
    private var bestRoundTrip = Double.infinity

    public init(start: Double, minimum: Double = 2_000_000, maximum: Double) {
        self.minimum = minimum
        self.start = start
        self.maximum = max(minimum, maximum)
        bitrate = min(max(start, minimum), max(minimum, maximum))
    }

    /// `loss` de 0 a 1; `sending` em bits/s. Acima do valor inicial, só sobe se a banda estiver em uso:
    /// sem isso não há prova de que caberia mais.
    public mutating func update(loss: Double, roundTrip: Double, sending: Double, now: Double) {
        // O mínimo sobe devagar, para acompanhar mudanças de rede.
        bestRoundTrip = min(bestRoundTrip * 1.002 + 0.00001, roundTrip)
        let queued = roundTrip - bestRoundTrip
        if loss > 0.02 || queued > 0.12 {
            // Enviando quase nada, a oscilação é do próprio Wi-Fi: reduzir só pioraria a imagem.
            guard sending > bitrate * 0.25 else { return }
            lastTrouble = now
            guard now - lastDecrease > 0.6 else { return }
            lastDecrease = now
            let factor = loss > 0.15 ? 0.6 : loss > 0.06 ? 0.75 : 0.88
            bitrate = max(minimum, bitrate * factor)
        } else if now - lastTrouble > 3, now - lastIncrease > 1, sending > bitrate * 0.6 || bitrate < start {
            lastIncrease = now
            bitrate = min(maximum, bitrate * 1.05 + 200_000)
        }
    }
}
