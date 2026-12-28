import AppKit
import MonitorLinkShared
import ReceiverCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = PairingStore(app: "receiver")
    private lazy var service = ReceiverService(identity: .current(), store: store)
    private var window: ReceiverWindow?
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        do {
            let window = try ReceiverWindow(service: service)
            self.window = window
            service.onState = { [weak self] state in
                self?.window?.show(state)
                self?.keepAwake(state)
            }
            service.onDisconnect = { [weak self] in self?.window?.disconnected($0) }
            service.start()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } catch {
            let alert = NSAlert()
            alert.messageText = "O MonitorLink não pode funcionar neste Mac"
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        service.disconnect()
        usleep(150_000) // tempo de a despedida chegar ao MacBook
    }

    /// Um monitor em uso não pode apagar sozinho.
    private func keepAwake(_ state: ReceiverService.State) {
        if case .connected = state {
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "Mostrando a tela do MacBook")
            }
        } else if let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        }
    }

    @objc private func forgetDevices() {
        let alert = NSAlert()
        alert.messageText = "Esquecer os Macs pareados?"
        alert.informativeText = "Na próxima conexão será preciso confirmar o código de novo."
        alert.addButton(withTitle: "Esquecer")
        alert.addButton(withTitle: "Cancelar")
        if alert.runModal() == .alertFirstButtonReturn { store.removeAll() }
    }

    private func makeMenu() -> NSMenu {
        let bar = NSMenu(), item = NSMenuItem(), menu = NSMenu()
        bar.addItem(item)
        item.submenu = menu
        menu.addItem(withTitle: "Tela cheia", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]
        menu.addItem(withTitle: "Esquecer Macs pareados…", action: #selector(forgetDevices), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Encerrar MonitorLink", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return bar
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
