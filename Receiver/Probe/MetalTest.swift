import CoreVideo
import Metal
import QuartzCore

/// Compila o shader em tempo de execução e desenha um quadro decodificado em 2560×1440.
enum MetalTest {
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 position [[position]]; float2 uv; };
    vertex V vmain(uint i [[vertex_id]]) {
        float2 p = float2((i << 1) & 2, i & 2);
        V o; o.position = float4(p * 2 - 1, 0, 1); o.uv = float2(p.x, 1 - p.y); return o;
    }
    fragment float4 fmain(V in [[stage_in]], texture2d<float> y [[texture(0)]], texture2d<float> c [[texture(1)]]) {
        constexpr sampler s(filter::linear);
        float l = (y.sample(s, in.uv).r - 16.0/255) * 255.0/219;
        float2 uv = (c.sample(s, in.uv).rg - 128.0/255) * 255.0/224;
        return float4(saturate(float3(l + 1.5748*uv.y, l - 0.1873*uv.x - 0.4681*uv.y, l + 1.8556*uv.x)), 1);
    }
    """

    static func run(frame: CVPixelBuffer) throws -> [String] {
        let all = MTLCopyAllDevices().map { $0.name }.joined(separator: ", ")
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw ProbeError("Metal indisponível")
        }
        let library = try device.makeLibrary(source: source, options: nil)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = library.makeFunction(name: "vmain")
        pipeline.fragmentFunction = library.makeFunction(name: "fmain")
        pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm
        let state = try device.makeRenderPipelineState(descriptor: pipeline)

        var cacheOut: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cacheOut) == kCVReturnSuccess, let cache = cacheOut else {
            throw ProbeError("cache de texturas recusado")
        }
        func plane(_ index: Int, _ format: MTLPixelFormat) throws -> (CVMetalTexture, MTLTexture) {
            var out: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                nil, cache, frame, nil, format, CVPixelBufferGetWidthOfPlane(frame, index),
                CVPixelBufferGetHeightOfPlane(frame, index), index, &out)
            guard status == kCVReturnSuccess, let ref = out, let texture = CVMetalTextureGetTexture(ref) else {
                throw ProbeError("quadro não virou textura (\(status))")
            }
            return (ref, texture)
        }

        let (width, height) = (2560, 1440)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .private
        guard let target = device.makeTexture(descriptor: descriptor),
              let readback = device.makeBuffer(length: width * height * 4, options: .storageModeShared) else {
            throw ProbeError("sem memória de vídeo")
        }

        let count = 120
        let start = CACurrentMediaTime()
        for index in 0..<count {
            // Refeito a cada quadro, como na transmissão real.
            let luma = try plane(0, .r8Unorm), chroma = try plane(1, .rg8Unorm)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let commands = queue.makeCommandBuffer(),
                  let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw ProbeError("GPU recusou o desenho") }
            encoder.setRenderPipelineState(state)
            encoder.setFragmentTexture(luma.1, index: 0)
            encoder.setFragmentTexture(chroma.1, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            if index == count - 1, let blit = commands.makeBlitCommandEncoder() {
                blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: width, height: height, depth: 1), to: readback,
                          destinationOffset: 0, destinationBytesPerRow: width * 4, destinationBytesPerImage: width * height * 4)
                blit.endEncoding()
            }
            commands.commit()
            commands.waitUntilCompleted()
            if let error = commands.error { throw ProbeError("erro da GPU: \(error.localizedDescription)") }
            withExtendedLifetime((luma.0, chroma.0)) {}
        }
        let ms = (CACurrentMediaTime() - start) * 1000 / Double(count)

        // Lê a imagem de volta: tem de haver variedade de tons, não uma tela lisa.
        let pixels = readback.contents().bindMemory(to: UInt8.self, capacity: width * height * 4)
        var tones = Set<UInt8>()
        for i in stride(from: 1, to: width * height * 4, by: 4 * 997) { tones.insert(pixels[i]) }
        let families = [("mac1", MTLGPUFamily.mac1), ("mac2", .mac2)].filter { device.supportsFamily($0.1) }.map { $0.0 }
        return [
            "Placas: \(all)",
            "Metal: \(device.name), família \(families.isEmpty ? "não informada" : families.joined(separator: "+"))",
            String(format: "   desenho em 2560×1440: %.1f ms por quadro; imagem %@", ms, tones.count > 32 ? "correta" : "SUSPEITA (lisa)"),
        ]
    }
}
