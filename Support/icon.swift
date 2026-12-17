// Draws the app icon: the bird from the welcome screen, white on the accent teal.
import AppKit

let size = 1024.0
let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(srgbRed: 0.13, green: 0.68, blue: 0.69, alpha: 1), ending: NSColor(srgbRed: 0.04, green: 0.44, blue: 0.46, alpha: 1))!
        .draw(in: plate, angle: -90)
    let configuration = NSImage.SymbolConfiguration(pointSize: 400, weight: .regular).applying(.init(paletteColors: [.white]))
    guard let bird = NSImage(systemSymbolName: "bird.fill", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return false }
    // Fit the bird into the middle of the plate, keeping its shape.
    let scale = min(520 / bird.size.width, 520 / bird.size.height)
    let fitted = NSSize(width: bird.size.width * scale, height: bird.size.height * scale)
    bird.draw(in: NSRect(x: (size - fitted.width) / 2, y: (size - fitted.height) / 2, width: fitted.width, height: fitted.height))
    return true
}
let folder = URL(filePath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! bitmap.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
    }
}
