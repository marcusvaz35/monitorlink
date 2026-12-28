import CoreMedia
import MonitorLinkShared
import ScreenCaptureKit

/// Captura uma única tela, pelo ID. O macOS só entrega quadros quando algo muda.
final class ScreenCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    private let queue: DispatchQueue
    private let onFrame: (CVPixelBuffer, UInt64) -> Void
    private let onStop: (String) -> Void
    private var stream: SCStream?

    /// Os avisos chegam em `queue`.
    init(queue: DispatchQueue, onFrame: @escaping (CVPixelBuffer, UInt64) -> Void, onStop: @escaping (String) -> Void) {
        self.queue = queue
        self.onFrame = onFrame
        self.onStop = onStop
    }

    func start(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int) async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw WireError("sem permissão de Gravação de Tela. Libere em Ajustes > Privacidade e Segurança e abra o app de novo")
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw WireError("a tela virtual não está disponível para captura")
        }
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = true
        configuration.queueDepth = 6

        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                              configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() {
        let stream = self.stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let buffer = CMSampleBufferGetImageBuffer(sample),
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        // Mesmo relógio de monotonicMicros().
        let shown = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        onFrame(buffer, shown > 0 ? UInt64(shown * 1_000_000) : monotonicMicros())
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.onStop("a captura parou (\(error.localizedDescription))") }
    }
}
