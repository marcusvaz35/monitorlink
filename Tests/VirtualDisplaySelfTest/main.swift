// Teste real da Etapa 2: cria o monitor no macOS e confere o que o sistema relata.
// Uso: VirtualDisplaySelfTest [pasta-para-captura]
import AppKit
import VirtualDisplay

@MainActor var failures = 0
@MainActor func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    print("\(ok ? "PASSOU" : "FALHOU")  \(name)\(detail.isEmpty ? "" : "  [\(detail)]")")
}
@MainActor func eventually(within seconds: Double = 6, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > end { return false }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return true
}
@MainActor func active(_ m: VirtualDisplayManager) -> DisplaySnapshot? {
    if case .active(let s) = m.state { return s } else { return nil }
}
func run(_ tool: String, _ args: [String]) -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
    p.standardOutput = pipe; p.standardError = pipe
    guard (try? p.run()) != nil else { return "não executou" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

@MainActor func selfTest() async {
    let before = Set(DisplaySnapshot.onlineDisplays())
    let manager = VirtualDisplayManager()
    check("API de monitor virtual disponível", VirtualDisplayManager.isSupported)

    await manager.start(resolution: .fullHD)
    guard let s = active(manager) else { return check("Monitor 1920x1080 criado", false, "\(manager.state)") }
    let id = s.displayID
    check("Monitor 1920x1080 criado", s.pixelWidth == 1920 && s.pixelHeight == 1080, "id \(id), \(s.refreshRate) Hz")
    check("É uma tela nova", !before.contains(id))
    check("Não é espelhamento", !s.isMirrored)
    check("Área própria, sem sobrepor outras telas", before.allSatisfy {
        CGDisplayBounds($0).intersection(s.bounds).isEmpty }, "\(s.bounds)")

    let screenKey = NSDeviceDescriptionKey("NSScreenNumber")
    func screen() -> NSScreen? { NSScreen.screens.first { $0.deviceDescription[screenKey] as? CGDirectDisplayID == id } }
    let listed = await eventually { screen() != nil }
    check("Apps enxergam a tela (NSScreen)", listed, screen()?.localizedName ?? "ausente")
    let profiler = run("/usr/sbin/system_profiler", ["SPDisplaysDataType"])
    check("Informações do Sistema lista a tela", profiler.contains("MonitorLink"))

    if let screen = screen() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "MonitorLink: janela de teste"
        let text = NSTextField(labelWithString: "Janela na tela virtual")
        text.font = .systemFont(ofSize: 48); text.frame = NSRect(x: 40, y: 110, width: 640, height: 70)
        window.contentView?.addSubview(text)
        window.setFrameOrigin(NSPoint(x: screen.frame.midX - 350, y: screen.frame.midY - 150))
        window.orderFrontRegardless()
        let moved = await eventually {
            // Pergunta ao servidor de janelas, não ao próprio NSWindow.
            let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            guard let w = info.first(where: { $0[kCGWindowNumber as String] as? Int == window.windowNumber }),
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { return false }
            return CGDisplayBounds(id).contains(rect)
        }
        check("Janela aparece só na tela virtual", moved)
        if CommandLine.arguments.count > 1 {
            let path = CommandLine.arguments[1] + "/tela-virtual.png"
            let index = (DisplaySnapshot.activeDisplays().firstIndex(of: id) ?? 1) + 1
            let out = run("/usr/sbin/screencapture", ["-x", "-D", "\(index)", path])
            print("INFO    captura da tela \(index): \(out.isEmpty ? path : out)")
        }
        window.close()
    }

    check("Troca para 2560x1440", VirtualDisplayManager.select(.quadHD, on: id))
    let refreshed = await eventually { active(manager)?.pixelWidth == 2560 && active(manager)?.pixelHeight == 1440 }
    check("Gerenciador acompanha a troca de resolução", refreshed)

    manager.stop()
    // Há relatos de monitor que não some depois de trocar de modo; por isso desligamos após a troca.
    let gone = await eventually { !DisplaySnapshot.onlineDisplays().contains(id) }
    check("Tela some ao desligar, mesmo após trocar de modo", gone)

    var cycles = 0
    for resolution in [DisplayResolution.quadHD, .fullHD, .quadHD] {
        await manager.start(resolution: resolution)
        guard let s = active(manager), s.pixelWidth == Int(resolution.pixelSize.width), !s.isMirrored else { break }
        manager.stop()
        guard await eventually({ !DisplaySnapshot.onlineDisplays().contains(s.displayID) }) else { break }
        cycles += 1
    }
    check("Liga e desliga 3 vezes seguidas", cycles == 3, "\(cycles)/3, \(manager.state)")
    check("Telas voltam ao estado inicial", Set(DisplaySnapshot.onlineDisplays()) == before)
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    await selfTest()
    print(failures == 0 ? "RESULTADO: tudo passou" : "RESULTADO: \(failures) falha(s)")
    exit(failures == 0 ? 0 : 1)
}
app.run()
