import AppKit

func iconPNG(pixels: Int) throws -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw CocoaError(.fileWriteUnknown)
    }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context

    let size = CGFloat(pixels)
    let tile = NSBezierPath(roundedRect: CGRect(x: size * 0.10, y: size * 0.10, width: size * 0.8, height: size * 0.8),
                            xRadius: size * 0.19, yRadius: size * 0.19)
    let gradient = NSGradient(
        starting: NSColor(srgbRed: 0.30, green: 0.23, blue: 0.77, alpha: 1),
        ending: NSColor(srgbRed: 0.51, green: 0.42, blue: 0.91, alpha: 1)
    )
    gradient?.draw(in: tile, angle: 70)
    NSColor.white.withAlphaComponent(0.96).setFill()
    NSBezierPath(roundedRect: CGRect(x: size * 0.29, y: size * 0.31, width: size * 0.42, height: size * 0.31),
                 xRadius: size * 0.042, yRadius: size * 0.042).fill()
    NSBezierPath(roundedRect: CGRect(x: size * 0.25, y: size * 0.63, width: size * 0.50, height: size * 0.09),
                 xRadius: size * 0.034, yRadius: size * 0.034).fill()
    NSColor(srgbRed: 0.37, green: 0.28, blue: 0.83, alpha: 1).setFill()
    NSBezierPath(roundedRect: CGRect(x: size * 0.43, y: size * 0.48, width: size * 0.14, height: size * 0.044),
                 xRadius: size * 0.022, yRadius: size * 0.022).fill()

    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return png
}

// ICNS 的每段由四字节类型、包含头部的长度和 PNG 数据组成。
func chunk(_ type: String, _ contents: Data) -> Data {
    var result = Data(type.utf8)
    var length = UInt32(contents.count + 8).bigEndian
    withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
    result.append(contents)
    return result
}

let formats = [
    ("icp4", 16), ("icp5", 32), ("ic11", 32), ("ic12", 64), ("ic07", 128),
    ("ic08", 256), ("ic13", 256), ("ic09", 512), ("ic14", 512), ("ic10", 1024)
]
var entries = Data()
for (type, pixels) in formats {
    entries.append(chunk(type, try iconPNG(pixels: pixels)))
}
try chunk("icns", entries).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
