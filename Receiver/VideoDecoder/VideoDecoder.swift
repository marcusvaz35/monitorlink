import CoreMedia
import MonitorLinkShared
import VideoToolbox

/// Decodifica H.264 por hardware. Um quadro por vez: no iMac 2012 leva ~2 ms em 1440p.
final class VideoDecoder {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var parameterSets: [Data] = []

    deinit { reset() }

    func reset() {
        if let session = session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        parameterSets = []
    }

    func decode(_ payload: Data) throws -> CVPixelBuffer {
        var reader = ByteReader(payload)
        let count = try reader.get(UInt8.self)
        if count > 0 {
            let sets = try (0..<count).map { _ in try reader.take(Int(try reader.get(UInt16.self))) }
            if sets != parameterSets { try configure(sets) }
        }
        guard let session = session, let format = format else { throw WireError("quadro antes do keyframe") }
        let sample = try makeSample(reader.rest(), format)
        var image: CVPixelBuffer?
        var result: OSStatus = noErr
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, buffer, _, _ in
            result = status
            image = buffer
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        guard status == noErr, result == noErr, let decoded = image else {
            throw WireError("quadro não decodificado (\(status), \(result))")
        }
        return decoded
    }

    private func configure(_ sets: [Data]) throws {
        reset()
        guard sets.count >= 2, sets.allSatisfy({ !$0.isEmpty }) else { throw WireError("parâmetros de vídeo inválidos") }
        var created: CMFormatDescription?
        let buffers = sets.map { [UInt8]($0) }
        let sizes = buffers.map { $0.count }
        func withPointers(_ index: Int, _ list: [UnsafePointer<UInt8>]) -> OSStatus {
            guard index < buffers.count else {
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: list.count, parameterSetPointers: list, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &created)
            }
            return buffers[index].withUnsafeBufferPointer { withPointers(index + 1, list + [$0.baseAddress!]) }
        }
        let status = withPointers(0, [])
        guard status == noErr, let format = created else { throw WireError("parâmetros de vídeo inválidos (\(status))") }

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var newSession: VTDecompressionSession?
        let sessionStatus = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, outputCallback: nil, decompressionSessionOut: &newSession)
        guard sessionStatus == noErr, let session = newSession else { throw WireError("decodificador recusado (\(sessionStatus))") }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        self.session = session
        self.format = format
        parameterSets = sets
    }

    private func makeSample(_ data: Data, _ format: CMVideoFormatDescription) throws -> CMSampleBuffer {
        guard !data.isEmpty else { throw WireError("quadro vazio") }
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let buffer = block else { throw WireError("sem memória para o quadro") }
        status = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: buffer, offsetIntoDestination: 0, dataLength: data.count)
        }
        var sample: CMSampleBuffer?
        var size = data.count
        guard status == noErr, CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: buffer, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
            sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
            let ready = sample else { throw WireError("quadro inválido") }
        return ready
    }
}
