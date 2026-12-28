// Ponta a ponta de verdade neste Mac: tela virtual → captura → H.264 → UDP cifrado → remontagem →
// decodificação → Metal. Só o Wi-Fi é substituído pela rede interna, com perda simulada.
// Uso: StreamSelfTest [pasta-para-imagem] [fullHD|quadHD]
//      StreamSelfTest --receiver <nome> [segundos] [fullHD|quadHD]
//      (transmite o padrão de teste para um MonitorLink Receiver já aberto, inclusive o do iMac)
import AppKit
import CoreImage
import MonitorLinkShared
import Network
import ReceiverCore
import SenderCore
import VirtualDisplay

setvbuf(stdout, nil, _IOLBF, 0)
@MainActor var failures = 0
@MainActor func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    print("\(ok ? "PASSOU" : "FALHOU")  \(name)\(detail.isEmpty ? "" : "  [\(detail)]")")
}
@MainActor func eventually(within seconds: Double = 8, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > end { return false }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return true
}

/// Conteúdo conhecido: três cores fixas, texto e uma barra em movimento quando `moving`.
final class PatternView: NSView {
    var moving = true
    var offset: CGFloat = 0
    private let noise: NSImage = {
        let side = 1200
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: side * 4, bitsPerPixel: 32)!
        var state: UInt32 = 1
        for i in 0..<(side * side * 4) {
            state = state &* 1664525 &+ 1013904223
            rep.bitmapData![i] = i % 4 == 3 ? 255 : UInt8(state >> 24)
        }
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(rep)
        return image
    }()
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        let third = bounds.width / 3
        for (i, color) in [NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
                           NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)].enumerated() {
            color.setFill()
            NSRect(x: third * CGFloat(i), y: bounds.height / 2, width: third, height: bounds.height / 2).fill()
        }
        for line in 0..<12 {
            ("Texto de teste \(line): nitidez em 11 pontos, ação, coração, 0123456789" as NSString)
                .draw(at: NSPoint(x: 20, y: 20 + line * 18), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black])
        }
        NSColor.black.setFill()
        NSRect(x: offset, y: bounds.height / 2 - 60, width: 80, height: 40).fill()
        // Conteúdo caro: textura com ruído rolando, pior que uma página ou vídeo comum.
        let area = NSRect(x: bounds.width / 2, y: 0, width: bounds.width / 2, height: bounds.height / 2 - 70)
        noise.draw(in: area, from: NSRect(x: offset / 4, y: offset / 3, width: area.width / 2, height: area.height / 2), operation: .copy, fraction: 1)
    }
}

final class Latest: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?, total = 0
    func set(_ new: CVPixelBuffer) { lock.lock(); buffer = new; total += 1; lock.unlock() }
    var value: CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return buffer }
    var count: Int { lock.lock(); defer { lock.unlock() }; return total }
}

@MainActor func selfTest() async throws {
    let resolution: DisplayResolution = CommandLine.arguments.last == "quadHD" ? .quadHD : .fullHD
    let width = Int(resolution.pixelSize.width), height = Int(resolution.pixelSize.height)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }

    let external = CommandLine.arguments.count > 2 && CommandLine.arguments[1] == "--receiver" ? CommandLine.arguments[2] : nil

    // Lado do iMac
    let service = ReceiverService(identity: .init(id: "teste-r", name: "MonitorLink Autoteste"), store: PairingStore(url: folder.appendingPathComponent("r.json")))
    let video = try VideoView()
    let output = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 480, height: 270), styleMask: [.titled], backing: .buffered, defer: false)
    output.isReleasedWhenClosed = false
    output.title = "MonitorLink: autoteste"
    output.contentView = video
    output.orderFrontRegardless()
    let latest = Latest()
    var codes: [String] = [], waiting = false
    service.onFrame = { latest.set($0); video.show($0, timestamp: $1) }
    video.onShown = { service.shown($0) }
    service.onState = { state in
        waiting = false
        switch state {
        case .waiting: waiting = true
        case .pairing(_, let code, let answer):
            codes.append(code)
            // Pessoa lenta: passa do limite de silêncio da conexão, que não pode valer aqui.
            DispatchQueue.main.asyncAfter(deadline: .now() + 11.5) { answer(true) }
        default: break
        }
    }
    if external == nil { service.start() } else { output.close(); waiting = true }
    guard await eventually({ waiting }) else { return check("Receiver anuncia na rede", false) }

    // Lado do MacBook
    let browser = ReceiverBrowser()
    var found: FoundReceiver?
    browser.onChange = { found = $0.first { $0.name.hasPrefix(external ?? "MonitorLink Autoteste") } ?? found }
    browser.start()
    guard await eventually({ found != nil }) else { return check("Descoberta automática", false) }
    check("Descoberta automática", true)

    let displays = VirtualDisplayManager()
    await displays.start(resolution: resolution)
    guard case .active(let display) = displays.state else { return check("Tela virtual", false, "\(displays.state)") }
    defer { displays.stop() }
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    _ = await eventually { NSScreen.screens.contains { $0.deviceDescription[key] as? CGDirectDisplayID == display.displayID } }
    guard let screen = NSScreen.screens.first(where: { $0.deviceDescription[key] as? CGDirectDisplayID == display.displayID }) else {
        return check("Tela virtual visível", false)
    }
    let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.level = .screenSaver
    let pattern = PatternView(frame: NSRect(origin: .zero, size: screen.frame.size))
    window.contentView = pattern
    window.setFrame(screen.frame, display: true)
    window.orderFrontRegardless()
    let animation = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
        MainActor.assumeIsolated {
            guard pattern.moving else { return }
            pattern.offset = (pattern.offset + 7).truncatingRemainder(dividingBy: pattern.bounds.width)
            pattern.setNeedsDisplay(pattern.bounds)
        }
    }
    defer { animation.invalidate(); window.close(); output.close() }

    let store = PairingStore(url: folder.appendingPathComponent("s.json"))
    var stats: [StreamStats] = [], closed: String?? = nil
    func connect() async throws -> SenderSession? {
        let session = SenderSession(endpoint: found!.endpoint, identity: .init(id: "teste-s", name: "Autoteste S"), store: store, maximumBitrate: 25e6)
        var ready = false
        closed = nil
        session.onPairing = { _, code, answer in
            if external != nil { print("INFO    código: \(code) (confirme no Receiver)") }
            codes.append(code); answer(true)
        }
        session.onReady = { _ in ready = true }
        session.onStats = { stats.append($0) }
        session.onClosed = { closed = .some($0) }
        session.start()
        guard await eventually(within: external == nil ? 20 : 90, { ready || closed != nil }), ready else {
            check("Conexão", false, "\(String(describing: closed))"); return nil
        }
        let start = latest.count
        try await session.stream(displayID: display.displayID, width: width, height: height, fps: 30)
        guard await eventually({ external != nil || latest.count > start }) else { check("Primeiro quadro", false); return nil }
        return session
    }
    func summary(_ name: String, minimumFPS: Double) {
        let s = stats.suffix(max(1, stats.count - 2))
        func mean(_ v: (StreamStats) -> Double) -> Double { s.map(v).reduce(0, +) / Double(max(1, s.count)) }
        check(name, mean(\.fps) >= minimumFPS, String(format: "%.0f fps, %.1f Mbps (alvo %.1f), perda %.1f%%, ida e volta %.0f ms, latência %.0f ms",
              mean(\.fps), mean(\.megabits), mean(\.targetMegabits), mean(\.loss) * 100, mean(\.roundTripMs), mean(\.latencyMs)))
    }

    guard let first = try await connect() else { return }
    if external != nil {
        let seconds = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3]) ?? 30 : 30
        for _ in 0..<seconds {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            guard closed == nil else { return check("Transmissão até o fim", false, "\(String(describing: closed))") }
            if let s = stats.last {
                print(String(format: "INFO    %2.0f fps  %5.1f/%4.1f Mbps  perda %4.1f%%  ida e volta %4.0f ms  latência %4.0f ms",
                             s.fps, s.megabits, s.targetMegabits, s.loss * 100, s.roundTripMs, s.latencyMs))
            }
        }
        summary("Média", minimumFPS: 15)
        first.stop()
        _ = await eventually { closed != nil }
        return
    }
    check("Pareamento: código igual nos dois lados", codes.count == 2 && codes[0] == codes[1])
    check("Vídeo no tamanho da tela virtual", CVPixelBufferGetWidth(latest.value!) == width && CVPixelBufferGetHeight(latest.value!) == height, "\(width)×\(height)")
    stats = []
    try await Task.sleep(nanoseconds: 7_000_000_000)
    summary("Rede boa", minimumFPS: 24)
    check("O teste exige da rede de verdade", (stats.last?.megabits ?? 0) > 5, String(format: "%.1f Mbps", stats.last?.megabits ?? 0))

    pattern.moving = false
    try await Task.sleep(nanoseconds: 2_500_000_000)
    let bitmap = NSBitmapImageRep(ciImage: CIImage(cvPixelBuffer: latest.value!))
    func near(_ x: Double, _ expected: (Double, Double, Double)) -> Bool {
        guard let c = bitmap.colorAt(x: Int(Double(width) * x), y: height / 4)?.usingColorSpace(.sRGB) else { return false }
        return abs(c.redComponent - expected.0) < 0.12 && abs(c.greenComponent - expected.1) < 0.12 && abs(c.blueComponent - expected.2) < 0.12
    }
    check("Cores chegam certas (vermelho, verde, azul)", near(1 / 6, (1, 0, 0)) && near(0.5, (0, 1, 0)) && near(5 / 6, (0, 0, 1)))
    if CommandLine.arguments.count > 1 {
        let path = CommandLine.arguments[1] + "/recebido-\(resolution.rawValue).png"
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("INFO    imagem recebida: \(path)")
    }
    stats = []
    try await Task.sleep(nanoseconds: 2_500_000_000)
    check("Tela parada quase não usa a rede", stats.suffix(3).allSatisfy { $0.megabits < 0.5 }, String(format: "%.2f Mbps", stats.last?.megabits ?? -1))

    pattern.moving = true
    first.setSimulatedLoss(0.08)
    stats = []
    try await Task.sleep(nanoseconds: 8_000_000_000)
    summary("Perda de 8%: continua e reduz o bitrate", minimumFPS: 18)
    check("Bitrate caiu com a perda", (stats.last?.targetMegabits ?? 99) < 11, String(format: "%.1f Mbps", stats.last?.targetMegabits ?? -1))

    first.setSimulatedLoss(1)
    try await Task.sleep(nanoseconds: 2_000_000_000)
    let stuck = latest.count
    first.setSimulatedLoss(0)
    let recovered = await eventually(within: 4) { latest.count > stuck + 20 }
    check("Rede muda por 2 s: a imagem volta sozinha", recovered)

    first.stop()
    let ended = await eventually { closed != nil && waiting }
    check("Desconectar avisa os dois lados", ended)

    let before = codes.count
    if let again = try await connect() {
        check("Reconexão não pede código de novo", codes.count == before)
        again.stop()
        _ = await eventually { closed != nil }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do { try await selfTest() } catch { check("Execução", false, "\(error)") }
    print(failures == 0 ? "RESULTADO: tudo passou" : "RESULTADO: \(failures) falha(s)")
    exit(failures == 0 ? 0 : 1)
}
app.run()
