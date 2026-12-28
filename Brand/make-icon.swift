// Desenha a logo do MonitorLink: dois monitores entrelaçados como elos.
// Uso: swift Brand/make-icon.swift   (gera Brand/MonitorLink.icns e Brand/MonitorLink.png)
import AppKit

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func rgb(_ hex: Int) -> CGColor {
        CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, 1])!
    }

    // Base no padrão de ícones do macOS: 824 pontos com margem e sombra leve.
    let base = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(pixels) / 1024), blur: 24 * CGFloat(pixels) / 1024, color: CGColor(gray: 0, alpha: 0.3))
    c.addPath(base); c.setFillColor(rgb(0x1469F0)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(base); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [rgb(0x3FA2FF), rgb(0x0A4FE0)] as CFArray, locations: [0, 1])!,
                         start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    c.restoreGState()

    let line: CGFloat = 46
    let back = CGRect(x: 212, y: 500, width: 384, height: 260), front = CGRect(x: 428, y: 368, width: 384, height: 260)
    func screen(_ rect: CGRect, _ color: CGColor) {
        c.addPath(CGPath(roundedRect: rect, cornerWidth: 58, cornerHeight: 58, transform: nil))
        c.setStrokeColor(color); c.setLineWidth(line); c.strokePath()
    }
    /// Apaga um contorno fino em volta do elo que passa por cima, para os dois não se misturarem.
    func over(_ rect: CGRect, _ color: CGColor, clip: CGRect? = nil) {
        c.saveGState()
        if let clip { c.clip(to: clip) }
        c.saveGState()
        c.addPath(CGPath(roundedRect: rect, cornerWidth: 58, cornerHeight: 58, transform: nil).copy(strokingWithWidth: line + 36, lineCap: .butt, lineJoin: .round, miterLimit: 1))
        c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace: space, colors: [rgb(0x3FA2FF), rgb(0x0A4FE0)] as CFArray, locations: [0, 1])!,
                             start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
        c.restoreGState()
        screen(rect, color)
        c.restoreGState()
    }
    let light = rgb(0xA9D2FF), white = rgb(0xFFFFFF)
    screen(back, light)
    over(front, white)
    // No cruzamento da direita, o monitor de trás passa por cima: é o que faz o elo.
    over(back, light, clip: CGRect(x: 530, y: 548, width: 130, height: 160))
    // Pé do monitor da frente.
    c.setStrokeColor(white); c.setLineWidth(line); c.setLineCap(.round)
    c.move(to: CGPoint(x: 620, y: 368)); c.addLine(to: CGPoint(x: 620, y: 276)); c.strokePath()
    c.move(to: CGPoint(x: 536, y: 264)); c.addLine(to: CGPoint(x: 704, y: 264)); c.strokePath()
    NSGraphicsContext.current!.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appendingPathComponent("MonitorLink-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", folder.appendingPathComponent("MonitorLink.icns").path]
try tool.run()
tool.waitUntilExit()
try draw(1024).write(to: folder.appendingPathComponent("MonitorLink.png"))
try FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
