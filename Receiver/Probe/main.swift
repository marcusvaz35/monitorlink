import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 280))
    private let status = NSTextField(labelWithString: "Iniciando…")
    private let server = ProbeServer()
    private let lock = NSLock()
    private var lines: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildWindow()
        server.report = { [weak self] in self?.report() ?? "" }
        server.onStatus = { [weak self] text in
            DispatchQueue.main.async { self?.status.stringValue = text }
        }
        status.stringValue = "Medindo vídeo e placa gráfica (menos de 1 minuto)…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.measure()
            self?.server.start()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func measure() {
        add(SystemInfo.lines())
        var frame: CVPixelBuffer?
        for name in ["clip-1080p60", "clip-1440p60"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "mp4") else {
                add(["H.264: vídeo \(name) não encontrado no app"]); continue
            }
            do {
                let result = try DecodeTest.run(clip: url)
                frame = result.lastFrame
                add(result.lines)
            } catch { add(["H.264 \(name): FALHOU, \(error)"]) }
        }
        guard let last = frame else { return add(["Metal: não testado, sem quadro decodificado"]) }
        do { add(try MetalTest.run(frame: last)) } catch { add(["Metal: FALHOU, \(error)"]) }
        add(["Fim das medições locais"])
    }

    private func report() -> String {
        lock.lock(); defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }

    private func add(_ new: [String]) {
        lock.lock(); lines += new; lock.unlock()
        let all = report()
        DispatchQueue.main.async { self.text.string = all }
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "MonitorLink: teste do iMac"
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false

        let title = NSTextField(labelWithString: "MonitorLink")
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        status.textColor = .secondaryLabelColor
        text.isEditable = false
        text.font = .userFixedPitchFont(ofSize: 12)
        text.textContainerInset = NSSize(width: 10, height: 10)
        text.autoresizingMask = [.width]
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        let copy = NSButton(title: "Copiar relatório", target: self, action: #selector(copyReport))

        let stack = NSStackView(views: [title, status, scroll, copy])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = stack
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func copyReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report(), forType: .string)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
