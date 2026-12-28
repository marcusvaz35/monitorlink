import Foundation

/// Remonta quadros a partir de pacotes perdidos, repetidos ou fora de ordem.
/// Entrega em ordem e só quadros completos: H.264 depende do quadro anterior, então pular
/// um quadro sem recomeçar por um keyframe corromperia a imagem.
/// Lógica pura: o tempo (em segundos) vem de fora.
public final class FrameAssembler {
    public struct Frame {
        public let id: UInt32
        public let isKeyframe: Bool
        public let timestamp: UInt64
        public let data: Data
    }

    private struct Partial {
        var parts: [Data?] = []  // vazio: ainda não se sabe nada do quadro
        var received = 0
        var highestIndex = -1
        var isKeyframe = false
        var timestamp: UInt64 = 0
        var firstSeen: Double
        var lastProgress: Double
        var lastRequest = -Double.infinity
        var isComplete: Bool { !parts.isEmpty && received == parts.count }
    }

    /// Sem progresso por este tempo, esperar custa mais do que recomeçar.
    public var stallLimit = 0.35
    public var totalLimit = 2.0
    public var retryInterval = 0.04
    private let maxFramesAhead: UInt32 = 240

    private var partials: [UInt32: Partial] = [:]
    private var next: UInt32 = 1
    private var highest: UInt32 = 0
    private var waitingForKeyframe = true
    public private(set) var droppedFrames = 0

    public init() {}

    /// O decodificador rejeitou um quadro: só um keyframe conserta.
    public func restartFromKeyframe() {
        waitingForKeyframe = true
        partials = partials.filter { $0.value.isKeyframe }
    }

    public func insert(_ fragment: VideoFragment, now: Double) -> [Frame] {
        guard fragment.frame >= next, fragment.frame - next < maxFramesAhead || waitingForKeyframe else { return [] }
        if waitingForKeyframe && !fragment.isKeyframe && lowestKeyframe.map({ fragment.frame < $0 }) ?? true {
            noteSent(upTo: fragment.frame, now: now)
            return []
        }
        noteSent(upTo: fragment.frame, now: now)

        var partial = partials[fragment.frame] ?? Partial(firstSeen: now, lastProgress: now)
        if partial.parts.isEmpty {
            partial.parts = Array(repeating: nil, count: Int(fragment.count))
            partial.isKeyframe = fragment.isKeyframe
            partial.timestamp = fragment.timestamp
        }
        let index = Int(fragment.index)
        guard partial.parts.count == Int(fragment.count), partial.parts[index] == nil else { return [] }
        partial.parts[index] = fragment.data
        partial.received += 1
        partial.highestIndex = max(partial.highestIndex, index)
        partial.lastProgress = now
        partials[fragment.frame] = partial
        return partial.isComplete ? deliver() : []
    }

    /// O Sender informou até que quadro já enviou.
    public func noteSent(upTo frame: UInt32, now: Double) {
        guard frame > highest else { return }
        if !waitingForKeyframe, frame >= next, frame - next < maxFramesAhead {
            for id in max(highest &+ 1, next)...frame where partials[id] == nil {
                partials[id] = Partial(firstSeen: now, lastProgress: now)
            }
        }
        highest = frame
    }

    /// Chamar a cada poucos milissegundos.
    public func poll(now: Double) -> (missing: [Feedback.Missing], needsKeyframe: Bool) {
        if !waitingForKeyframe, let stuck = partials[next], !stuck.isComplete, isHopeless(stuck, now) {
            droppedFrames += 1
            restartFromKeyframe()
        }
        if waitingForKeyframe {
            for (id, partial) in partials where partial.isKeyframe && isHopeless(partial, now) { partials[id] = nil }
        }
        guard !waitingForKeyframe || lowestKeyframe != nil else { return ([], true) }

        let start = waitingForKeyframe ? lowestKeyframe! : next
        var missing: [Feedback.Missing] = []
        for id in partials.keys.sorted() where id >= start {
            guard var partial = partials[id], !partial.isComplete, now - partial.lastRequest >= retryInterval else { continue }
            let quiet = now - partial.lastProgress
            // Um pedaço posterior já chegou: é buraco. O fim do quadro pode só estar a caminho.
            let tailIsLate = quiet > 0.03 || (id < highest && quiet > 0.008)
            if partial.parts.isEmpty {
                guard tailIsLate else { continue }
                missing.append(.init(frame: id, indexes: []))
            } else {
                let limit = tailIsLate ? partial.parts.count : max(partial.highestIndex, 0)
                let holes = (0..<limit).filter { partial.parts[$0] == nil }.map { UInt16($0) }
                guard !holes.isEmpty else { continue }
                missing.append(.init(frame: id, indexes: holes))
            }
            partial.lastRequest = now
            partials[id] = partial
        }
        return (missing, false)
    }

    private var lowestKeyframe: UInt32? { partials.filter { $0.value.isKeyframe }.keys.min() }

    private func isHopeless(_ partial: Partial, _ now: Double) -> Bool {
        now - partial.lastProgress > stallLimit || now - partial.firstSeen > totalLimit
    }

    private func deliver() -> [Frame] {
        // Um keyframe completo dispensa tudo que veio antes dele.
        if let key = partials.filter({ $0.value.isKeyframe && $0.value.isComplete }).keys.max(), key >= next,
           waitingForKeyframe || key > next {
            if !waitingForKeyframe { droppedFrames += Int(key - next) }
            partials = partials.filter { $0.key >= key }
            next = key
            waitingForKeyframe = false
            if highest > key {
                let now = partials[key]!.lastProgress
                for id in (key + 1)...highest where partials[id] == nil && id - key < maxFramesAhead {
                    partials[id] = Partial(firstSeen: now, lastProgress: now)
                }
            }
        }
        guard !waitingForKeyframe else { return [] }
        var frames: [Frame] = []
        while let partial = partials[next], partial.isComplete {
            var data = Data(capacity: partial.parts.count * VideoFragment.maxData)
            partial.parts.forEach { data.append($0!) }
            frames.append(Frame(id: next, isKeyframe: partial.isKeyframe, timestamp: partial.timestamp, data: data))
            partials[next] = nil
            next += 1
        }
        return frames
    }
}
