import SenderCore
import SwiftUI
import VirtualDisplay

struct MainView: View {
    @ObservedObject var model: LinkModel

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 6) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 80, height: 80)
                    .accessibilityHidden(true)
                Text("MonitorLink").font(.title.weight(.semibold))
                Text("Your Mac. More Screen.").foregroundStyle(.secondary)
            }

            card {
                status(connectionColor, connectionText)
                Divider()
                status(displayColor, displayText)
            }

            if case .pairing(let name, let code) = model.phase {
                pairing(name, code)
            } else if model.phase == .idle {
                receivers
            } else if let stats = model.stats {
                metrics(stats)
            }

            if model.needsScreenPermission { permission }
            if let problem = model.problem {
                Text(problem).font(.callout).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                SettingsLink { Text("Configurações") }
                Spacer()
                if model.phase != .idle {
                    Button("Desconectar") { model.disconnect() }
                }
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 420)
        .background(Color(white: 0.955))
        .animation(.easeInOut(duration: 0.2), value: model.phase)
        .preferredColorScheme(.light) // identidade do produto: sempre fundo claro
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 14))
    }

    private func status(_ color: Color, _ text: String) -> some View {
        HStack {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text).fontWeight(.medium)
        }
        .accessibilityElement(children: .combine)
    }

    private var receivers: some View {
        card {
            if model.receivers.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Procurando… Abra o MonitorLink Receiver no iMac, no mesmo Wi-Fi.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(model.receivers) { receiver in
                HStack {
                    Image(systemName: "desktopcomputer").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(receiver.name)
                    Spacer()
                    Button("Conectar") { model.connect(receiver) }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func pairing(_ name: String, _ code: String) -> some View {
        card {
            Text("O mesmo código aparece em \(name)?").fontWeight(.medium)
            Text("\(String(code.prefix(3))) \(String(code.suffix(3)))")
                .font(.system(size: 34, weight: .semibold).monospacedDigit())
                .frame(maxWidth: .infinity)
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
            Text("Confirme nos dois Macs. Só é preciso na primeira vez.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Não") { model.answer(false) }
                Spacer()
                Button("É o mesmo código") { model.answer(true) }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func metrics(_ stats: StreamStats) -> some View {
        card {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                GridRow { metric("Resolução", resolutionText); metric("Quadros", String(format: "%.0f fps", stats.fps)) }
                GridRow {
                    metric("Bitrate", String(format: "%.1f de %.0f Mbps", stats.megabits, stats.targetMegabits))
                    metric("Latência estimada", stats.latencyMs > 0 ? String(format: "%.0f ms", stats.latencyMs) : "–")
                }
                GridRow { metric("Perda no Wi-Fi", String(format: "%.1f%%", stats.loss * 100)); metric("Ida e volta", String(format: "%.0f ms", stats.roundTripMs)) }
            }
            Text("Com a tela parada quase nada é enviado; é normal os quadros caírem a zero.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var permission: some View {
        card {
            Text("Falta a permissão de Gravação de Tela").fontWeight(.medium)
            Text("Ela permite enviar a segunda tela ao iMac. Ative o MonitorLink Sender na lista, feche e abra o app de novo.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Abrir Ajustes") { model.openScreenPermission() }
        }
    }

    private var resolutionText: String {
        guard case .active(let display) = model.displays.state else { return "–" }
        return "\(display.pixelWidth) × \(display.pixelHeight)"
    }

    private var connectionColor: Color {
        switch model.phase {
        case .idle: return .secondary
        case .streaming: return .green
        default: return .orange
        }
    }

    private var connectionText: String {
        switch model.phase {
        case .idle: return "Não conectado"
        case .connecting(let name): return "Conectando a \(name)…"
        case .pairing(let name, _): return "Pareando com \(name)"
        case .preparing(let name): return "Preparando a tela de \(name)…"
        case .streaming(let name): return "Conectado a \(name)"
        case .reconnecting(let name): return "Reconectando a \(name)…"
        }
    }

    private var displayColor: Color {
        switch model.displays.state {
        case .off: return .secondary
        case .starting: return .orange
        case .active(let s): return s.isMirrored ? .orange : .green
        case .failed: return .red
        }
    }

    private var displayText: String {
        switch model.displays.state {
        case .off: return "Monitor virtual desligado"
        case .starting: return "Ligando o monitor virtual…"
        case .active(let s): return s.isMirrored ? "Monitor espelhado: troque para estendido em Ajustes" : "Monitor virtual ativo"
        case .failed: return "O monitor virtual não ligou"
        }
    }
}
