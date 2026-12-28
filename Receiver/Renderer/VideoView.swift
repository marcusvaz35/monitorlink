import AppKit
import CoreVideo
import Metal
import MonitorLinkShared
import QuartzCore

/// Mostra o quadro mais recente, sem distorcer. Em 2560×1440 na tela do iMac cada pixel é exato;
/// em outros tamanhos usa ampliação linear, sem nitidez artificial.
public final class VideoView: NSView {
    /// Chamado em uma fila interna, quando o quadro foi entregue à tela.
    public var onShown: (UInt64) -> Void = { _ in }

    // Sem Xcode não há compilador `metal`: o shader é compilado ao abrir.
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 position [[position]]; float2 uv; };
    vertex V vmain(uint i [[vertex_id]]) {
        float2 p = float2((i << 1) & 2, i & 2);
        V o; o.position = float4(p * 2 - 1, 0, 1); o.uv = float2(p.x, 1 - p.y); return o;
    }
    fragment float4 fmain(V in [[stage_in]], texture2d<float> y [[texture(0)]], texture2d<float> c [[texture(1)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float l = (y.sample(s, in.uv).r - 16.0/255) * 255.0/219;
        float2 uv = (c.sample(s, in.uv).rg - 128.0/255) * 255.0/224;
        return float4(saturate(float3(l + 1.5748*uv.y, l - 0.1873*uv.x - 0.4681*uv.y, l + 1.8556*uv.x)), 1);
    }
    """

    private let metalLayer = CAMetalLayer()
    private let commands: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let cache: CVMetalTextureCache
    private let queue = DispatchQueue(label: "monitorlink.render", qos: .userInteractive)
    private let lock = NSLock()
    private var newest: (buffer: CVPixelBuffer, timestamp: UInt64, isNew: Bool)?
    private var isScheduled = false
    private var size = CGSize.zero

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device = device, let commands = device.makeCommandQueue() else {
            throw WireError("este Mac não oferece Metal")
        }
        let library = try device.makeLibrary(source: Self.source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "vmain")
        descriptor.fragmentFunction = library.makeFunction(name: "fmain")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let textures = cache else { throw WireError("a placa de vídeo recusou o cache de texturas") }
        self.commands = commands
        self.cache = textures
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        super.init(frame: .zero)
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer = metalLayer
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Pode ser chamado de qualquer fila. Se a tela não acompanha, só o mais novo é desenhado.
    public func show(_ buffer: CVPixelBuffer, timestamp: UInt64) { schedule((buffer, timestamp, true)) }

    public func clear() {
        lock.lock(); newest = nil; lock.unlock()
        CVMetalTextureCacheFlush(cache, 0)
    }

    public override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); resize() }
    public override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); resize() }
    public override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); resize() }

    private func resize() {
        let scale = window?.backingScaleFactor ?? 1
        metalLayer.contentsScale = scale
        lock.lock()
        size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        lock.unlock()
        schedule(nil)
    }

    private func schedule(_ frame: (CVPixelBuffer, UInt64, Bool)?) {
        lock.lock(); defer { lock.unlock() }
        if let frame = frame { newest = (frame.0, frame.1, frame.2) }
        guard newest != nil, !isScheduled else { return }
        isScheduled = true
        queue.async { autoreleasepool { self.draw() } }
    }

    private func draw() {
        lock.lock()
        isScheduled = false
        let size = self.size
        lock.unlock()
        guard size.width >= 1, size.height >= 1 else { return }
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        // Pode esperar a tela; por isso o quadro é escolhido depois.
        guard let drawable = metalLayer.nextDrawable() else { return }
        lock.lock()
        let current = newest
        newest?.isNew = false
        lock.unlock()
        guard let frame = current, let luma = texture(frame.buffer, 0, .r8Unorm), let chroma = texture(frame.buffer, 1, .rg8Unorm),
              let buffer = commands.makeCommandBuffer() else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setViewport(Self.fit(CGSize(width: CVPixelBufferGetWidth(frame.buffer), height: CVPixelBufferGetHeight(frame.buffer)), in: size))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(CVMetalTextureGetTexture(luma), index: 0)
        encoder.setFragmentTexture(CVMetalTextureGetTexture(chroma), index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        // As texturas precisam viver até a placa terminar.
        buffer.addCompletedHandler { [onShown] _ in
            withExtendedLifetime((luma, chroma, frame.buffer)) {}
            if frame.isNew { onShown(frame.timestamp) }
        }
        buffer.commit()
    }

    /// Maior área com a proporção do vídeo, em pixels inteiros.
    static func fit(_ video: CGSize, in area: CGSize) -> MTLViewport {
        let scale = min(area.width / video.width, area.height / video.height)
        let width = (video.width * scale).rounded(), height = (video.height * scale).rounded()
        return MTLViewport(originX: Double(((area.width - width) / 2).rounded(.down)), originY: Double(((area.height - height) / 2).rounded(.down)),
                           width: Double(width), height: Double(height), znear: 0, zfar: 1)
    }

    private func texture(_ buffer: CVPixelBuffer, _ plane: Int, _ format: MTLPixelFormat) -> CVMetalTexture? {
        var out: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, nil, format, CVPixelBufferGetWidthOfPlane(buffer, plane),
            CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &out)
        return out
    }
}
