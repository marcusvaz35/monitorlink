import AppKit
import MonitorLinkShared
import ReceiverCore

/// Painel claro enquanto espera; durante a transmissão, só o vídeo.
final class ReceiverWindow: NSWindow, NSWindowDelegate {
    private let service: ReceiverService
    private let video: VideoView
    private let panel = NSView()
    private let controls = NSVisualEffectView()
    private let status = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let code = NSTextField(labelWithString: "")
    private let pairingButtons = NSStackView()
    private let login = NSButton(checkboxWithTitle: "Abrir ao iniciar o Mac", target: nil, action: nil)
    private let fullScreenButton = NSButton(title: "Entrar em tela cheia", target: nil, action: nil)
    private var answer: ((Bool) -> Void)?
    private var isConnected = false
    private var hideControls: Timer?

    init(service: ReceiverService) throws {
        self.service = service
        video = try VideoView()
        super.init(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        title = "MonitorLink"
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .aqua) // identidade do produto: sempre fundo claro
        collectionBehavior = .fullScreenPrimary
        contentMinSize = NSSize(width: 480, height: 400)
        delegate = self
        buildPanel()
        buildVideo()
        center()
        setFrameAutosaveName("principal")

        service.onFrame = { [weak self, video] buffer, timestamp in
            video.show(buffer, timestamp: timestamp)
            DispatchQueue.main.async { self?.frameArrived() }
        }
        video.onShown = { [weak service] in service?.shown($0) }
        show(.starting)
    }

    func show(_ state: ReceiverService.State) {
        answer = nil
        code.isHidden = true
        pairingButtons.isHidden = true
        isConnected = false
        switch state {
        case .starting: status.stringValue = "Iniciando…"
        case .waiting:
            status.stringValue = "Pronto para conectar"
            if detail.stringValue.isEmpty { detail.stringValue = "No MacBook, abra o MonitorLink Sender e clique em Conectar." }
        case .pairing(let name, let digits, let reply):
            status.stringValue = "Conectar a \(name)?"
            detail.stringValue = "Confirme se o mesmo código aparece no MacBook. Só é preciso na primeira vez."
            code.stringValue = "\(digits.prefix(3)) \(digits.suffix(3))"
            code.isHidden = false
            pairingButtons.isHidden = false
            answer = reply
        case .connected(let name):
            isConnected = true
            status.stringValue = "Conectado a \(name)"
            detail.stringValue = "Aguardando a imagem…"
        case .failed(let message):
            status.stringValue = message
            detail.stringValue = ""
        }
        if !isConnected { showPanel() }
    }

    func disconnected(_ reason: String?) {
        detail.stringValue = reason.map { "Última conexão: \($0). O MacBook reconecta sozinho quando a rede volta." } ?? ""
    }

    // MARK: Vídeo

    private func frameArrived() {
        guard isConnected, video.isHidden else { return }
        video.isHidden = false
        panel.isHidden = true
        flashControls()
        if UserDefaults.standard.bool(forKey: "fullScreen"), !styleMask.contains(.fullScreen) { toggleFullScreen(nil) }
    }

    private func showPanel() {
        hideControls?.invalidate()
        controls.isHidden = true
        video.isHidden = true
        panel.isHidden = false
        video.clear()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        flashControls()
    }

    /// Aparece ao mexer o mouse e some sozinho.
    private func flashControls() {
        guard !video.isHidden else { return }
        controls.isHidden = false
        hideControls?.invalidate()
        hideControls = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.controls.isHidden = true
            if self.styleMask.contains(.fullScreen) { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    // Lembra a escolha: na próxima conexão a imagem já abre do mesmo jeito.
    func windowDidEnterFullScreen(_ notification: Notification) { fullScreenChanged(true) }
    func windowDidExitFullScreen(_ notification: Notification) { fullScreenChanged(false) }

    private func fullScreenChanged(_ full: Bool) {
        UserDefaults.standard.set(full, forKey: "fullScreen")
        fullScreenButton.title = full ? "Sair da tela cheia" : "Entrar em tela cheia"
    }

    override func cancelOperation(_ sender: Any?) {
        if styleMask.contains(.fullScreen) { toggleFullScreen(nil) }
    }

    // MARK: Ações

    @objc private func accept() { answer?(true); answer = nil; pairingButtons.isHidden = true; detail.stringValue = "Aguardando a confirmação no MacBook…" }
    @objc private func refuse() { answer?(false); answer = nil }
    @objc private func disconnectNow() { service.disconnect() }

    @objc private func toggleLogin() {
        do { try LoginItem.set(login.state == .on) } catch {
            let alert = NSAlert()
            alert.messageText = "Não foi possível mudar o início automático"
            alert.informativeText = "\((error as? WireError)?.description ?? error.localizedDescription)"
            alert.beginSheetModal(for: self)
        }
        login.state = LoginItem.isEnabled ? .on : .off
    }

    // MARK: Montagem

    private func buildPanel() {
        let content = contentView!
        let logo = NSImageView(image: NSApp.applicationIconImage)
        logo.setAccessibilityElement(false)
        logo.widthAnchor.constraint(equalToConstant: 88).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 88).isActive = true
        let name = NSTextField(labelWithString: "MonitorLink")
        name.font = .systemFont(ofSize: 28, weight: .semibold)
        let slogan = NSTextField(labelWithString: "Your Mac. More Screen.")
        slogan.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 17, weight: .medium)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        detail.preferredMaxLayoutWidth = 380
        code.font = .monospacedDigitSystemFont(ofSize: 48, weight: .semibold)

        let yes = NSButton(title: "É o mesmo código", target: self, action: #selector(accept))
        yes.keyEquivalent = "\r"
        pairingButtons.setViews([NSButton(title: "Não", target: self, action: #selector(refuse)), yes], in: .center)
        pairingButtons.spacing = 12
        login.target = self
        login.action = #selector(toggleLogin)
        login.state = LoginItem.isEnabled ? .on : .off

        let stack = NSStackView(views: [logo, name, slogan, status, detail, code, pairingButtons, login])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(32, after: slogan)
        stack.setCustomSpacing(16, after: detail)
        stack.setCustomSpacing(28, after: pairingButtons)
        panel.wantsLayer = true
        panel.layer?.backgroundColor = NSColor(white: 0.965, alpha: 1).cgColor
        fill(panel, in: content)
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: panel.centerYAnchor),
        ])
    }

    private func buildVideo() {
        let content = contentView!
        video.isHidden = true
        fill(video, in: content)

        fullScreenButton.target = self
        fullScreenButton.action = #selector(toggleFullScreen(_:))
        let stop = NSButton(title: "Desconectar", target: self, action: #selector(disconnectNow))
        let bar = NSStackView(views: [fullScreenButton, stop])
        bar.spacing = 12
        bar.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        controls.material = .popover
        controls.blendingMode = .withinWindow
        controls.state = .active
        controls.wantsLayer = true
        controls.layer?.cornerRadius = 12
        controls.layer?.masksToBounds = true
        controls.isHidden = true
        fill(bar, in: controls)
        controls.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(controls)
        NSLayoutConstraint.activate([
            controls.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            controls.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -32),
        ])
        content.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func fill(_ view: NSView, in parent: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: parent.leadingAnchor), view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            view.topAnchor.constraint(equalTo: parent.topAnchor), view.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }
}
