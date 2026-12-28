import SwiftUI
import VirtualDisplay

struct SettingsView: View {
    @ObservedObject var model: LinkModel
    @AppStorage("resolution") private var resolution = DisplayResolution.quadHD
    @AppStorage("fps") private var fps = 30
    @AppStorage("maximumMegabits") private var maximum = 25

    var body: some View {
        Form {
            Picker("Resolução", selection: $resolution) {
                ForEach(DisplayResolution.allCases) { Text($0.label).tag($0) }
            }
            Picker("Quadros por segundo", selection: $fps) {
                Text("30").tag(30)
                Text("60").tag(60)
            }
            Picker("Bitrate máximo", selection: $maximum) {
                ForEach(Settings.bitrateOptions, id: \.self) { Text("\($0) Mbps").tag($0) }
            }
            Text("O bitrate se ajusta sozinho ao Wi-Fi, até o máximo escolhido.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .fixedSize()
        .preferredColorScheme(.light)
        .onChange(of: resolution) { model.restart() }
        .onChange(of: fps) { model.restart() }
        .onChange(of: maximum) { model.applyBitrateLimit() }
    }
}
