// Lado do MacBook: acha o app de teste do iMac, traz o relatório e mede a rede.
// Uso: NetworkProbe [arquivo-de-saída] [Mbps,Mbps,...]
import Foundation
import Network

struct Failure: Error, CustomStringConvertible { let description: String }

/// Conexão de controle: uma linha enviada, uma linha JSON recebida.
final class Control: @unchecked Sendable {
    let connection: NWConnection
    private let queue = DispatchQueue(label: "control")
    private var buffer = Data()

    init(_ endpoint: NWEndpoint) {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        connection = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: options))
        connection.start(queue: queue)
    }

    func send(_ line: String) { connection.send(content: Data((line + "\n").utf8), completion: .contentProcessed { _ in }) }

    func ask(_ line: String, timeout: Double = 10) throws -> [String: Any] {
        send(line)
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let data = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[buffer.index(after: end)...])
                return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            }
            let done = DispatchSemaphore(value: 0)
            var chunk: Data?
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in chunk = data; done.signal() }
            guard done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success, let chunk else {
                throw Failure(description: "o outro Mac parou de responder")
            }
            buffer += chunk
        }
    }
}

var output = ""
func say(_ text: String) { print(text); output += text + "\n" }

func discover(timeout: Double) throws -> NWEndpoint {
    let browser = NWBrowser(for: .bonjour(type: "_mlprobe._tcp", domain: nil), using: .tcp)
    let found = DispatchSemaphore(value: 0)
    var endpoint: NWEndpoint?
    var problem = "nenhum app de teste encontrado na rede em \(Int(timeout)) s"
    browser.browseResultsChangedHandler = { results, _ in
        if endpoint == nil, let first = results.first { endpoint = first.endpoint; found.signal() }
    }
    browser.stateUpdateHandler = { if case .waiting(let e) = $0 { problem = "busca bloqueada: \(e)" } }
    browser.start(queue: DispatchQueue(label: "browser"))
    defer { browser.cancel() }
    guard found.wait(timeout: .now() + timeout) == .success, let endpoint else { throw Failure(description: problem) }
    return endpoint
}

/// Envia em ritmo constante, como o Sender fará, e compara com o que chegou.
func measure(_ control: Control, host: NWEndpoint.Host, port: NWEndpoint.Port, id: UInt32, mbps: Double) throws {
    let seconds = 5.0, size = 1200
    _ = try control.ask("begin \(id)")
    let udp = NWConnection(host: host, port: port, using: .udp)
    let ready = DispatchSemaphore(value: 0)
    udp.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
    udp.start(queue: DispatchQueue(label: "udp", qos: .userInteractive))
    guard ready.wait(timeout: .now() + 5) == .success else { throw Failure(description: "UDP não conectou") }
    defer { udp.cancel() }

    let perSecond = mbps * 1_000_000 / 8 / Double(size)
    let total = Int(perSecond * seconds)
    var payload = Data((0..<size).map { _ in UInt8.random(in: 0...255) })
    var sent = 0
    let start = ProcessInfo.processInfo.systemUptime
    while sent < total {
        let due = min(total, Int((ProcessInfo.processInfo.systemUptime - start) * perSecond) + 1)
        udp.batch {
            while sent < due {
                withUnsafeBytes(of: id.bigEndian) { payload.replaceSubrange(0..<4, with: $0) }
                withUnsafeBytes(of: UInt32(sent).bigEndian) { payload.replaceSubrange(4..<8, with: $0) }
                udp.send(content: payload, completion: .idempotent)
                sent += 1
            }
        }
        usleep(1000)
    }
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    usleep(500_000)
    let r = try control.ask("end")
    let received = r["received"] as? Int ?? 0, bytes = r["bytes"] as? Int ?? 0
    let duration = r["seconds"] as? Double ?? 0
    say(String(format: "UDP %3.0f Mbps: enviado %.1f, recebido %.1f Mbps, perda %.2f%%, fora de ordem %d, maior pausa %.0f ms",
               mbps, Double(sent * size) * 8 / elapsed / 1e6, duration > 0 ? Double(bytes) * 8 / duration / 1e6 : 0,
               100 * Double(sent - received) / Double(sent), r["late"] as? Int ?? 0, r["maxGapMs"] as? Double ?? 0))
}

setvbuf(stdout, nil, _IOLBF, 0)
do {
    print("Procurando o app de teste na rede…")
    let control = Control(try discover(timeout: 25))
    let info = try control.ask("info")
    say(info["report"] as? String ?? "sem relatório")
    guard let number = info["udpPort"] as? Int, let port = NWEndpoint.Port(rawValue: UInt16(number)),
          case .hostPort(let host, _)? = control.connection.currentPath?.remoteEndpoint else {
        throw Failure(description: "endereço do outro Mac desconhecido")
    }
    var pings: [Double] = []
    for _ in 0..<50 {
        let start = ProcessInfo.processInfo.systemUptime
        _ = try control.ask("ping")
        pings.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        usleep(20_000)
    }
    pings.sort()
    say(String(format: "Ida e volta na rede: mediana %.1f ms, 95%% até %.1f ms, pior %.1f ms", pings[25], pings[47], pings[49]))
    let rates = CommandLine.arguments.count > 2
        ? CommandLine.arguments[2].split(separator: ",").compactMap { Double($0) } : [25.0, 40, 60, 100]
    for (index, rate) in rates.enumerated() {
        try measure(control, host: host, port: port, id: UInt32(index + 1), mbps: rate)
    }
    control.send("bye")
    usleep(300_000)
    if CommandLine.arguments.count > 1 {
        try output.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
    }
} catch {
    print("FALHOU: \(error)")
    exit(1)
}
