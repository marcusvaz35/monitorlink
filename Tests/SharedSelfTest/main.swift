// Testa o protocolo sem rede: perdas, repetição, desordem, adulteração e pareamento.
import CryptoKit
import Foundation
import MonitorLinkShared

setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    print("\(ok ? "PASSOU" : "FALHOU")  \(name)\(detail.isEmpty ? "" : "  [\(detail)]")")
}

struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
}

/// Rede simulada em passos de 1 ms, com reenvio seletivo e keyframe a pedido.
func simulate(loss: Double, blackout: ClosedRange<Double>? = nil, seed: UInt64)
    -> (delivered: Int, sent: Int, intact: Bool, ordered: Bool, keyframes: Int, worstWait: Double) {
    var random = Random(state: seed)
    let assembler = FrameAssembler()
    var wire: [(due: Double, payload: Data)] = [], requests: [(due: Double, feedback: Feedback)] = []
    var history: [UInt32: [Data]] = [:], originals: [UInt32: Data] = [:], sentAt: [UInt32: Double] = [:]
    var frame: UInt32 = 0, keyframes = 0, wantKey = true, lastKey = -1.0
    var delivered: [UInt32] = [], intact = true, worst = 0.0, now = 0.0, nextFrame = 0.0

    func transmit(_ payload: Data) {
        let dark = blackout?.contains(now) ?? false
        for _ in 0..<(Double.random(in: 0..<1, using: &random) < 0.03 ? 2 : 1)  // 3% repetidos
        where !dark && Double.random(in: 0..<1, using: &random) >= loss {
            wire.append((now + 0.005 + Double.random(in: 0..<0.004, using: &random), payload))  // desordem
        }
    }
    while now < 12 {
        if now >= nextFrame, now < 10 {
            nextFrame += 1.0 / 30
            frame += 1
            let key = wantKey && now - lastKey > 0.3
            if key { wantKey = false; keyframes += 1; lastKey = now }
            let data = Data((0..<Int.random(in: 500...(key ? 90_000 : 30_000), using: &random)).map { UInt8(truncatingIfNeeded: $0 &* Int(frame)) })
            originals[frame] = data
            sentAt[frame] = now
            history[frame] = VideoFragment.split(frame: frame, isKeyframe: key, timestamp: UInt64(frame), data: data)
            history[frame &- 90] = nil
            history[frame]!.forEach(transmit)
        }
        for item in wire where item.due <= now {
            guard let fragment = try? VideoFragment(item.payload) else { intact = false; continue }
            for out in assembler.insert(fragment, now: now) {
                if out.data != originals[out.id] { intact = false }
                worst = max(worst, now - sentAt[out.id]!)
                delivered.append(out.id)
            }
        }
        wire.removeAll { $0.due <= now }
        if Int(now * 1000) % 100 == 0 { assembler.noteSent(upTo: frame, now: now) }
        if Int(now * 1000) % 10 == 0 {
            let (missing, needsKey) = assembler.poll(now: now)
            var feedback = Feedback()
            feedback.missing = missing
            feedback.needsKeyframe = needsKey
            if (needsKey || !missing.isEmpty) && Double.random(in: 0..<1, using: &random) >= loss {
                requests.append((now + 0.007, try! Feedback(feedback.encoded())))
            }
        }
        for request in requests where request.due <= now {
            if request.feedback.needsKeyframe { wantKey = true }
            for item in request.feedback.missing {
                guard let parts = history[item.frame] else { continue }
                (item.indexes.isEmpty ? Array(parts.indices) : item.indexes.map(Int.init)).forEach { if $0 < parts.count { transmit(parts[$0]) } }
            }
        }
        requests.removeAll { $0.due <= now }
        now += 0.001
    }
    return (delivered.count, Int(frame), intact, zip(delivered, delivered.dropFirst()).allSatisfy { $0 < $1 }, keyframes, worst)
}

for (loss, minimum) in [(0.0, 1.0), (0.05, 0.99), (0.15, 0.97), (0.30, 0.80)] {
    let r = simulate(loss: loss, seed: 42)
    let ratio = Double(r.delivered) / Double(r.sent)
    check("Perda de \(Int(loss * 100))%: quadros íntegros e em ordem", r.intact && r.ordered && ratio >= minimum,
          String(format: "%d de %d, %d keyframes, pior espera %.0f ms", r.delivered, r.sent, r.keyframes, r.worstWait * 1000))
}
let dark = simulate(loss: 0.02, blackout: 4.0...5.5, seed: 7)
check("Rede muda por 1,5 s: volta sozinha por keyframe", dark.intact && dark.ordered && dark.keyframes >= 2 && dark.delivered > 230,
      "\(dark.delivered) de \(dark.sent), \(dark.keyframes) keyframes")

// Pacotes
let key = SymmetricKey(size: .bits256)
let sealer = PacketSealer(key: key, session: 9), opener = PacketOpener(key: key, session: 9)
let packet = try sealer.seal(.video, Data(repeating: 5, count: Wire.maxPayload))
check("Pacote cabe no limite e abre", packet.count == Wire.maxDatagram && opener.open(packet)?.payload.count == Wire.maxPayload)
check("Qualquer byte alterado é recusado", packet.indices.allSatisfy { var p = packet; p[$0] ^= 1; return opener.open(p) == nil })
check("Outra sessão, outra chave e truncado são recusados",
      PacketOpener(key: key, session: 8).open(packet) == nil && PacketOpener(key: SymmetricKey(size: .bits256), session: 9).open(packet) == nil
      && (0..<40).allSatisfy { opener.open(packet.prefix($0)) == nil })

// Pareamento
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: folder) }
let storeS = PairingStore(url: folder.appendingPathComponent("s.json")), storeR = PairingStore(url: folder.appendingPathComponent("r.json"))
func handshake(_ a: PairingStore, _ b: PairingStore) throws -> (codes: [String?], keys: [SessionKeys]) {
    let s = Handshake(role: .sender, identity: .init(id: "S", name: "MacBook"), store: a)
    let r = Handshake(role: .receiver, identity: .init(id: "R", name: "iMac"), store: b)
    guard case .send(let welcome) = try r.receive(try s.start()),
          case .agreed(let reveal?, let codeS) = try s.receive(welcome),
          case .agreed(nil, let codeR) = try r.receive(reveal),
          case .verified = try r.receive(try s.confirmation()),
          case .verified = try s.receive(try r.confirmation()) else { throw WireError("sequência errada") }
    if codeS != nil { try s.savePairing(); try r.savePairing() }
    return ([codeS, codeR], [try s.keys(), try r.keys()])
}
let first = try handshake(storeS, storeR)
check("Primeira vez: mesmo código de 6 dígitos nos dois", first.codes[0] != nil && first.codes[0] == first.codes[1] && first.codes[0]!.count == 6)
check("Chaves cruzadas batem e são diferentes por direção",
      first.keys[0].videoOut == first.keys[1].videoIn && first.keys[0].controlIn == first.keys[1].controlOut
      && first.keys[0].videoOut != first.keys[0].videoIn && first.keys[0].session == first.keys[1].session)
let second = try handshake(PairingStore(url: folder.appendingPathComponent("s.json")), PairingStore(url: folder.appendingPathComponent("r.json")))
check("Depois: conecta sem código e com chaves novas", second.codes == [nil, nil] && second.keys[0].videoOut != first.keys[0].videoOut)
let mode = (try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("s.json").path)[.posixPermissions] as? Int) ?? 0
check("Arquivo de pareamento só o usuário lê", mode == 0o600, String(mode, radix: 8))
let forged = PairingStore(url: folder.appendingPathComponent("x.json"))
forged.save(secret: Data(repeating: 1, count: 32), for: "R", name: "falso")
check("Mac com segredo errado é recusado", (try? handshake(forged, storeR)) == nil)

// Bitrate
var rate = RateController(start: 12e6, maximum: 25e6)
for i in 0..<20 { rate.update(loss: 0.2, roundTrip: 0.01, sending: 12e6, now: Double(i) * 0.5) }
let low = rate.bitrate
for i in 20..<200 { rate.update(loss: 0, roundTrip: 0.01, sending: rate.bitrate, now: Double(i) * 0.5) }
check("Bitrate desce com perda e volta a subir", low <= 3e6 && rate.bitrate > 20e6, String(format: "%.1f → %.1f Mbps", low / 1e6, rate.bitrate / 1e6))
var calm = RateController(start: 12e6, maximum: 25e6)
for i in 0..<40 { calm.update(loss: 0.1, roundTrip: i % 2 == 0 ? 0.01 : 0.3, sending: 0.3e6, now: Double(i) * 0.5) }
check("Oscilação do Wi-Fi com a tela quase parada não derruba o bitrate", calm.bitrate == 12e6, String(format: "%.1f Mbps", calm.bitrate / 1e6))
var idle = RateController(start: 12e6, maximum: 25e6)
for i in 0..<10 { idle.update(loss: 0.2, roundTrip: 0.01, sending: 12e6, now: Double(i) * 0.5) }
let fallen = idle.bitrate
for i in 10..<80 { idle.update(loss: 0, roundTrip: 0.01, sending: 0.3e6, now: Double(i) * 0.5) }
check("Depois de cair, volta ao inicial mesmo com pouco movimento", fallen < 4e6 && idle.bitrate >= 12e6 && idle.bitrate < 14e6,
      String(format: "%.1f → %.1f Mbps", fallen / 1e6, idle.bitrate / 1e6))

print(failures == 0 ? "RESULTADO: tudo passou" : "RESULTADO: \(failures) falha(s)")
exit(failures == 0 ? 0 : 1)
