import CoreWLAN
import Foundation

enum SystemInfo {
    static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "desconhecido" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "desconhecido" }
        return String(cString: buffer)
    }

    static var isTranslated: Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("sysctl.proc_translated", &value, &size, nil, 0) == 0 && value == 1
    }

    static func lines() -> [String] {
        let info = ProcessInfo.processInfo
        var out = [
            "Modelo: \(sysctl("hw.model"))",
            "Processador: \(sysctl("machdep.cpu.brand_string"))",
            "macOS: \(info.operatingSystemVersionString)",
            "Memória: \(info.physicalMemory / 1_073_741_824) GB",
        ]
        if isTranslated { out.append("Aviso: rodando sob Rosetta, não é um Mac Intel") }
        // Nome da rede não é lido: não é necessário para o teste.
        if let wifi = CWWiFiClient.shared().interface(), wifi.powerOn(), let channel = wifi.wlanChannel() {
            let band = channel.channelBand == .band5GHz ? "5 GHz" : channel.channelBand == .band2GHz ? "2,4 GHz" : "outra faixa"
            out.append("Wi-Fi: \(band), canal \(channel.channelNumber), \(Int(wifi.transmitRate())) Mbps, sinal \(wifi.rssiValue()) dBm")
        } else {
            out.append("Wi-Fi: desligado ou ausente")
        }
        return out
    }
}
