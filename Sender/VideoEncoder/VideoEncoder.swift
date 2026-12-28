import CoreMedia
import MonitorLinkShared
import VideoToolbox

struct EncodedFrame {
    /// Nº de conjuntos de parâmetros (1 byte), cada um com tamanho (2 bytes) + dados; depois, o quadro em AVCC.
    let payload: Data
    let isKeyframe: Bool
    let timestamp: UInt64
}

/// Isola o codec, para testar HEVC depois sem mexer no resto.
protocol VideoEncoder: AnyObject {
    func setBitrate(_ bitsPerSecond: Double)
    func encode(_ buffer: CVPixelBuffer, timestamp: UInt64, forceKeyframe: Bool)
    func invalidate()
}

final class H264Encoder: VideoEncoder {
    private let session: VTCompressionSession
    private let output: (Result<EncodedFrame, WireError>) -> Void
    private var lastTime: UInt64 = 0

    /// `output` é chamado em uma fila do VideoToolbox.
    init(width: Int, height: Int, fps: Int, bitrate: Double,
         output: @escaping (Result<EncodedFrame, WireError>) -> Void) throws {
        self.output = output
        var created: VTCompressionSession?
        // Controle de taxa de baixa latência: cada quadro respeita o bitrate, sem rajadas que o Wi-Fi não aguenta.
        let specification: [CFString: Any] = [
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
        ]
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: specification as CFDictionary, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { throw WireError("codificador H.264 recusado (\(status))") }
        session = created
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ExpectedFrameRate: fps,
            // Keyframes são caros; o Receiver pede quando precisa.
            kVTCompressionPropertyKey_MaxKeyFrameInterval: fps * 60,
            kVTCompressionPropertyKey_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
        ]
        for (key, value) in properties { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
        setBitrate(bitrate)
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    func setBitrate(_ bitsPerSecond: Double) {
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: Int(bitsPerSecond) as CFNumber)
    }

    func encode(_ buffer: CVPixelBuffer, timestamp: UInt64, forceKeyframe: Bool) {
        // O tempo de apresentação tem de crescer, mesmo ao recodificar uma tela parada.
        lastTime = max(lastTime + 1, monotonicMicros())
        let options = forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: buffer, presentationTimeStamp: CMTime(value: CMTimeValue(lastTime), timescale: 1_000_000),
            duration: .invalid, frameProperties: options, infoFlagsOut: nil
        ) { [output] status, _, sample in
            guard status == noErr else { return output(.failure(WireError("falha ao codificar (\(status))"))) }
            // Sem amostra: o codificador descartou o quadro para respeitar o bitrate.
            guard let sample, let frame = Self.package(sample, timestamp: timestamp) else { return }
            output(.success(frame))
        }
        if status != noErr { output(.failure(WireError("falha ao codificar (\(status))"))) }
    }

    func invalidate() { VTCompressionSessionInvalidate(session) }

    private static func package(_ sample: CMSampleBuffer, timestamp: UInt64) -> EncodedFrame? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var payload = Data()
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            payload.put(UInt8(count))
            for index in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer else { return nil }
                payload.put(UInt16(size))
                payload.append(pointer, count: size)
            }
        } else {
            payload.put(UInt8(0))
        }
        let length = CMBlockBufferGetDataLength(block)
        var bytes = Data(count: length)
        let status = bytes.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
        }
        guard length > 0, status == noErr else { return nil }
        payload.append(bytes)
        return EncodedFrame(payload: payload, isKeyframe: isKeyframe, timestamp: timestamp)
    }
}
