import AppKit

let iconsetPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: iconsetPath, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let pad = s * 0.09
    let cardRect = NSRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let cardRadius = s * 0.22
    let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: cardRadius, yRadius: cardRadius)

    // Sleek dark slate-cyan background gradient
    let bgGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.18, alpha: 1.0),
        NSColor(calibratedRed: 0.03, green: 0.05, blue: 0.09, alpha: 1.0)
    ])
    bgGrad?.draw(in: cardPath, angle: -90)

    // Subtle cyan top glow
    let glowGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.0, green: 0.78, blue: 0.96, alpha: 0.35),
        NSColor(calibratedRed: 0.0, green: 0.78, blue: 0.96, alpha: 0.0)
    ])
    glowGrad?.draw(in: cardPath, relativeCenterPosition: NSPoint(x: 0, y: 0.55))

    // Border stroke
    NSColor(calibratedWhite: 1.0, alpha: 0.15).setStroke()
    cardPath.lineWidth = max(1.0, s * 0.015)
    cardPath.stroke()

    // Black Notch silhouette dropping from upper bezel
    let notchW = cardRect.width * 0.56
    let notchH = cardRect.height * 0.22
    let notchX = cardRect.midX - notchW / 2
    let notchY = cardRect.maxY - notchH - s * 0.04
    let notchPath = NSBezierPath(roundedRect: NSRect(x: notchX, y: notchY, width: notchW, height: notchH),
                                 xRadius: s * 0.06, yRadius: s * 0.06)
    NSColor.black.setFill()
    notchPath.fill()

    NSColor(calibratedRed: 0.0, green: 0.85, blue: 1.0, alpha: 0.85).setStroke()
    notchPath.lineWidth = max(1.0, s * 0.012)
    notchPath.stroke()

    // Play / Media & Tray glyph accents inside
    let dotR = s * 0.025
    let camDot = NSBezierPath(ovalIn: NSRect(x: cardRect.midX - dotR, y: notchY + notchH / 2 - dotR, width: dotR * 2, height: dotR * 2))
    NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.32, alpha: 1.0).setFill()
    camDot.fill()

    // Bottom glowing pill bar
    let barW = cardRect.width * 0.44
    let barH = s * 0.055
    let barRect = NSRect(x: cardRect.midX - barW / 2, y: cardRect.minY + cardRect.height * 0.25, width: barW, height: barH)
    let barPath = NSBezierPath(roundedRect: barRect, xRadius: barH / 2, yRadius: barH / 2)
    let pillGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.0, green: 0.82, blue: 0.98, alpha: 0.9),
        NSColor(calibratedRed: 0.25, green: 0.52, blue: 1.0, alpha: 0.9)
    ])
    pillGrad?.draw(in: barPath, angle: 0)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in specs {
    if let png = renderIcon(size: px) {
        try png.write(to: URL(fileURLWithPath: "\(iconsetPath)/\(name)"))
    }
}
