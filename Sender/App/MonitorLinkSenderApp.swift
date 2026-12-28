import AppKit
import SwiftUI

@main
struct MonitorLinkSenderApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var model = LinkModel()

    var body: some Scene {
        Window("MonitorLink", id: "main") {
            MainView(model: model)
                .onAppear { delegate.onQuit = { model.disconnect() } }
        }
        .windowResizability(.contentSize)
        SwiftUI.Settings { SettingsView(model: model) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onQuit: () -> Void = {}

    // Sem janela não haveria como desligar o monitor: fechar encerra e o remove.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        onQuit()
        usleep(150_000) // tempo de a despedida chegar ao iMac
    }
}
