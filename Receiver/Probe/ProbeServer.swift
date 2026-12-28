import Foundation
import Network

/// Anuncia o teste por Bonjour e conta pacotes UDP. Só existe enquanto o app está aberto,
/// não executa nada do que recebe e só devolve o relatório e as contagens.
final class ProbeServer {
    private struct Run {
        var seen = Set<UInt32>()
        var bytes = 0, late = 0, duplicated = 0
        var highest: UInt32 = 0
        var first = 0.0, last = 0.0, maxGap = 0.0
    }

    private static let maxPackets = 200_000
    private let queue = DispatchQueue(label: "probe.server", qos: .userInteractive)
    private var tcp: NWListener?
    private var udp: NWListener?
    private var clients: [ObjectIdentifier: NWConnection] = [:]
    private var run = Run()
    private var runID: UInt32 = 0
    var report: () -> String = { "" }
    var onStatus: (String) -> Void = { _ in }

    func start() {
        do {
            let udp = try NWListener(using: .udp)
            udp.newConnectionHandler = { [weak self] in self?.acceptUDP($0) }
            udp.stateUpdateHandler = { [weak self, weak udp] state in
                if case .ready = state { self?.startControl(udpPort: udp?.port?.rawValue ?? 0) }
                if case .failed(let error) = state { self?.onStatus("Rede: falhou (\(error))") }
            }
            udp.start(queue: queue)
            self.udp = udp
        } catch { onStatus("Rede: falhou (\(error))") }
    }

    private func startControl(udpPort: UInt16) {
        do {
            let options = NWProtocolTCP.Options()
            options.noDelay = true
            let tcp = try NWListener(using: NWParameters(tls: nil, tcp: options))
            tcp.service = NWListener.Service(name: "MonitorLink Teste", type: "_mlprobe._tcp")
            tcp.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: self?.onStatus("Rede: aguardando o MacBook. Deixe este app aberto.")
                case .failed(let error): self?.onStatus("Rede: falhou (\(error))")
                default: break
                }
            }
            tcp.newConnectionHandler = { [weak self] connection in
                guard let self = self else { return }
                self.track(connection)
                self.onStatus("Rede: MacBook conectado, medindo…")
                self.readLine(connection, buffer: Data(), udpPort: udpPort)
            }
            tcp.start(queue: queue)
            self.tcp = tcp
        } catch { onStatus("Rede: falhou (\(error))") }
    }

    private func track(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        clients[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.clients[key] = nil
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func readLine(_ connection: NWConnection, buffer: Data, udpPort: UInt16) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, done, error in
            guard let self = self, let data = data, error == nil else { connection.cancel(); return }
            var pending = buffer + data
            while let end = pending.firstIndex(of: 10) {
                let command = String(decoding: pending[pending.startIndex..<end], as: UTF8.self)
                pending = Data(pending[pending.index(after: end)...])
                self.handle(command, connection, udpPort)
            }
            if done || pending.count > 1024 { connection.cancel(); return }
            self.readLine(connection, buffer: pending, udpPort: udpPort)
        }
    }

    private func handle(_ command: String, _ connection: NWConnection, _ udpPort: UInt16) {
        let parts = command.split(separator: " ")
        var reply: [String: Any] = [:]
        switch parts.first {
        case "info": reply = ["udpPort": Int(udpPort), "report": report()]
        case "ping": reply = ["ok": true]
        case "begin":
            runID = parts.count > 1 ? UInt32(parts[1]) ?? 0 : 0
            run = Run()
            reply = ["ok": true]
        case "end":
            reply = ["received": run.seen.count, "bytes": run.bytes, "late": run.late,
                     "duplicated": run.duplicated, "seconds": run.last - run.first, "maxGapMs": run.maxGap * 1000]
        case "bye": onStatus("Rede: teste concluído. Pode fechar este app."); return
        default: return
        }
        guard var data = try? JSONSerialization.data(withJSONObject: reply) else { return }
        data.append(10)
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func acceptUDP(_ connection: NWConnection) {
        track(connection)
        receive(connection)
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self = self, error == nil else { connection.cancel(); return }
            if let data = data, data.count >= 8 { self.count(data) }
            self.receive(connection)
        }
    }

    private func count(_ data: Data) {
        let b = [UInt8](data.prefix(8))
        let id = b[0..<4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let sequence = b[4..<8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard id == runID, run.seen.count < Self.maxPackets else { return }
        guard run.seen.insert(sequence).inserted else { run.duplicated += 1; return }
        let now = ProcessInfo.processInfo.systemUptime
        if run.seen.count == 1 { run.first = now } else { run.maxGap = max(run.maxGap, now - run.last) }
        run.last = now
        run.bytes += data.count
        if sequence < run.highest { run.late += 1 } else { run.highest = sequence }
    }
}
