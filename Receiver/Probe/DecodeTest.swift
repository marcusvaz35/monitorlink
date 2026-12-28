import AVFoundation
import VideoToolbox

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

/// Decodifica vídeo real gerado pelo codificador do Apple Silicon e mede velocidade.
enum DecodeTest {
    struct Result {
        let lines: [String]
        let lastFrame: CVPixelBuffer
    }

    static func run(clip: URL) throws -> Result {
        let samples = try loadSamples(clip)
        guard let format = CMSampleBufferGetFormatDescription(samples[0]) else { throw ProbeError("vídeo sem formato") }
        let size = CMVideoFormatDescriptionGetDimensions(format)

        var created: VTDecompressionSession?
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        let status = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
            decompressionSessionOut: &created)
        guard status == noErr, let session = created else { throw ProbeError("decodificador recusado (\(status))") }
        defer { VTDecompressionSessionInvalidate(session) }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)

        var value: Unmanaged<CFTypeRef>?
        let query = VTSessionCopyProperty(
            session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
            allocator: nil, valueOut: &value)
        let flag = value?.takeRetainedValue() as? Bool
        let hardware = query == noErr && flag != nil ? (flag == true ? "sim" : "não") : "não informado"

        // Um quadro por vez: mede o atraso que a decodificação acrescenta.
        var times: [Double] = []
        var last: CVPixelBuffer?
        var failures = 0
        for sample in samples {
            let start = CACurrentMediaTime()
            let result = VTDecompressionSessionDecodeFrame(
                session, sampleBuffer: sample, flags: [], infoFlagsOut: nil
            ) { status, _, image, _, _ in
                if status == noErr, let image = image { last = image } else { failures += 1 }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(session)
            if result != noErr { failures += 1 }
            times.append((CACurrentMediaTime() - start) * 1000)
        }
        guard let frame = last else { throw ProbeError("nenhum quadro decodificado") }

        // Fila cheia: mede a velocidade máxima.
        let lock = NSLock()
        var decoded = 0
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < 3 {
            for sample in samples {
                VTDecompressionSessionDecodeFrame(
                    session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil
                ) { status, _, image, _, _ in
                    if status == noErr, image != nil { lock.lock(); decoded += 1; lock.unlock() }
                }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(session)
        }
        let fps = Double(decoded) / (CACurrentMediaTime() - start)

        times.sort()
        let median = times[times.count / 2], p95 = times[times.count * 95 / 100]
        return Result(lines: [
            "H.264 \(size.width)×\(size.height), por hardware: \(hardware)",
            String(format: "   máximo %.0f quadros/s; por quadro: mediana %.1f ms, 95%% até %.1f ms; falhas: %d",
                   fps, median, p95, failures),
        ], lastFrame: frame)
    }

    private static func loadSamples(_ url: URL) throws -> [CMSampleBuffer] {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else { throw ProbeError("vídeo de teste ausente") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        guard reader.startReading() else { throw ProbeError("vídeo de teste ilegível") }
        var samples: [CMSampleBuffer] = []
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) > 0 { samples.append(sample) }
        }
        guard !samples.isEmpty else { throw ProbeError("vídeo de teste vazio") }
        return samples
    }
}
