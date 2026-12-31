import AppKit
import Foundation

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)

func ensureDir(_ url: URL) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
}

func writeJSON(_ object: Any, to url: URL) throws {
    try ensureDir(url.deletingLastPathComponent())
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url)
}

func makeBitmap(width: Int, height: Int, hasAlpha: Bool) -> NSBitmapImageRep {
    NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: hasAlpha ? 4 : 3,
        hasAlpha: hasAlpha,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
}

func savePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    try ensureDir(url.deletingLastPathComponent())
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "Icon", code: 1)
    }
    try data.write(to: url)
}

func saveOpaquePNG(width: Int, height: Int, to url: URL, draw: (CGSize) -> Void) throws {
    let canvas = makeBitmap(width: width, height: height, hasAlpha: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
    draw(CGSize(width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()

    // Flatten onto an opaque RGB CGImage (no alpha channel; required for tvOS back layers & Top Shelf).
    guard let src = canvas.cgImage,
          let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: width,
              height: height,
              bitsPerComponent: 8,
              bytesPerRow: width * 4,
              space: space,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          ) else {
        throw NSError(domain: "Icon", code: 2)
    }
    ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.03, blue: 0.14, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.draw(src, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let flat = ctx.makeImage() else { throw NSError(domain: "Icon", code: 3) }
    try ensureDir(url.deletingLastPathComponent())
    let rep = NSBitmapImageRep(cgImage: flat)
    guard let data = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "Icon", code: 4) }
    try data.write(to: url)
}

func saveTransparentPNG(width: Int, height: Int, to url: URL, draw: (CGSize) -> Void) throws {
    let rep = makeBitmap(width: width, height: height, hasAlpha: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    draw(CGSize(width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    try savePNG(rep, to: url)
}

func drawBackdropGradient(in rect: NSRect, atmospheric: Bool = false) {
    let base = atmospheric
        ? NSGradient(colors: [
            NSColor(srgbRed: 0.035, green: 0.025, blue: 0.08, alpha: 1),
            NSColor(srgbRed: 0.085, green: 0.05, blue: 0.21, alpha: 1),
            NSColor(srgbRed: 0.14, green: 0.08, blue: 0.34, alpha: 1)
        ])!
        : NSGradient(colors: [
            NSColor(srgbRed: 0.09, green: 0.045, blue: 0.23, alpha: 1),
            NSColor(srgbRed: 0.21, green: 0.11, blue: 0.48, alpha: 1),
            NSColor(srgbRed: 0.43, green: 0.30, blue: 0.93, alpha: 1)
        ])!
    base.draw(in: rect, angle: atmospheric ? 28 : 58)

    // Soft top-right indigo-violet bloom for depth.
    if let bloom = NSGradient(colors: [
        NSColor(srgbRed: 0.62, green: 0.48, blue: 1.0, alpha: atmospheric ? 0.24 : 0.42),
        NSColor(srgbRed: 0.45, green: 0.30, blue: 0.95, alpha: atmospheric ? 0.08 : 0.14),
        NSColor(srgbRed: 0.12, green: 0.06, blue: 0.27, alpha: 0.0)
    ]) {
        let center = NSPoint(x: rect.width * (atmospheric ? 0.72 : 0.78), y: rect.height * (atmospheric ? 0.68 : 0.82))
        let radius = max(rect.width, rect.height) * (atmospheric ? 0.56 : 0.72)
        bloom.draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
    }

    // Subtle cool cyan-blue rim accent on the lower-left edge.
    if let rim = NSGradient(colors: [
        NSColor(srgbRed: 0.24, green: 0.52, blue: 0.98, alpha: atmospheric ? 0.12 : 0.22),
        NSColor(srgbRed: 0.12, green: 0.06, blue: 0.27, alpha: 0.0)
    ]) {
        let center = NSPoint(x: rect.width * 0.16, y: rect.height * 0.14)
        let radius = max(rect.width, rect.height) * 0.58
        rim.draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
    }

    // Gentle vignette on the atmospheric Top Shelf fallback.
    if atmospheric, let vignette = NSGradient(colors: [
        NSColor.clear,
        NSColor(srgbRed: 0.02, green: 0.015, blue: 0.05, alpha: 0.52)
    ]) {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        vignette.draw(fromCenter: center, radius: min(rect.width, rect.height) * 0.28, toCenter: center, radius: max(rect.width, rect.height) * 0.68, options: [.drawsAfterEndingLocation])
    }
}

func drawMiruMark(in size: CGSize, fontFraction: CGFloat, alpha: CGFloat = 1.0, shadowStrength: CGFloat = 0.28) {
    let fontSize = size.height * fontFraction
    let font = NSFont(name: "HiraginoSans-W8", size: fontSize) ?? NSFont.systemFont(ofSize: fontSize, weight: .black)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(srgbRed: 0.04, green: 0.02, blue: 0.14, alpha: shadowStrength)
    shadow.shadowBlurRadius = max(4, size.height * 0.065)
    shadow.shadowOffset = NSSize(width: 0, height: -max(2, size.height * 0.018))
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.white.withAlphaComponent(alpha),
        .shadow: shadow,
        .kern: fontSize * 0.04
    ]
    let text = NSAttributedString(string: "見る", attributes: attrs)
    let line = CTLineCreateWithAttributedString(text)
    let ink = CTLineGetImageBounds(line, NSGraphicsContext.current?.cgContext)
    let x = (size.width - ink.width) / 2 - ink.origin.x
    let y = (size.height - ink.height) / 2 - ink.origin.y
    if let ctx = NSGraphicsContext.current?.cgContext {
        ctx.saveGState()
        if let color = shadow.shadowColor?.cgColor {
            ctx.setShadow(offset: shadow.shadowOffset, blur: shadow.shadowBlurRadius, color: color)
        }
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

// 1. macOS Miru.icns
let iconsetDir = root.appendingPathComponent("Tools/Miru.iconset")
try ensureDir(iconsetDir)
for n in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = n * scale
        let s = CGFloat(px)
        try saveTransparentPNG(width: px, height: px, to: iconsetDir.appendingPathComponent("icon_\(n)x\(n)\(scale == 2 ? "@2x" : "").png")) { _ in
            let rect = NSRect(x: s * 0.09, y: s * 0.09, width: s * 0.82, height: s * 0.82)
            let shape = NSBezierPath(roundedRect: rect, xRadius: s * 0.185, yRadius: s * 0.185)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            drawBackdropGradient(in: rect)
            NSGraphicsContext.restoreGraphicsState()
            drawMiruMark(in: CGSize(width: s, height: s), fontFraction: 0.34, shadowStrength: 0.25)
        }
    }
}
func chunk(_ name: String, _ bytes: Data) -> Data {
    Data(name.utf8) + withUnsafeBytes(of: UInt32(bytes.count + 8).bigEndian) { Data($0) } + bytes
}
var icons = Data()
for (n, key) in [(16, "icp4"), (32, "icp5"), (128, "ic07"), (256, "ic08"), (512, "ic09")] {
    for (suffix, type) in [("", key), ("@2x", [16: "ic11", 32: "ic12", 128: "ic13", 256: "ic14", 512: "ic10"][n]!)] {
        icons += chunk(type, try Data(contentsOf: iconsetDir.appendingPathComponent("icon_\(n)x\(n)\(suffix).png")))
    }
}
try chunk("icns", icons).write(to: root.appendingPathComponent("Miru/Miru.icns"))

// 2. tvOS Assets.xcassets -> App Icon & Top Shelf Image.brandassets
let xcassets = root.appendingPathComponent("Miru/Assets.xcassets")
let brand = xcassets.appendingPathComponent("App Icon & Top Shelf Image.brandassets")
try? fm.removeItem(at: xcassets)

try writeJSON([
    "info": ["author": "xcode", "version": 1]
], to: xcassets.appendingPathComponent("Contents.json"))

try writeJSON([
    "assets": [
        ["filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"],
        ["filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"],
        ["filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"],
        ["filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"]
    ],
    "info": ["author": "xcode", "version": 1]
], to: brand.appendingPathComponent("Contents.json"))

func buildIconStack(name: String, width: Int, height: Int, include2x: Bool) throws {
    let stack = brand.appendingPathComponent("\(name).imagestack")
    try writeJSON([
        "info": ["author": "xcode", "version": 1],
        "layers": [
            ["filename": "Front.imagestacklayer"],
            ["filename": "Back.imagestacklayer"]
        ]
    ], to: stack.appendingPathComponent("Contents.json"))

    for layer in ["Front", "Back"] {
        let layerDir = stack.appendingPathComponent("\(layer).imagestacklayer")
        try writeJSON(["info": ["author": "xcode", "version": 1]], to: layerDir.appendingPathComponent("Contents.json"))
        let imageset = layerDir.appendingPathComponent("Content.imageset")

        var entries: [[String: Any]] = []
        let scales = include2x ? [1, 2] : [1]
        for scale in scales {
            let filename = scale == 2 ? "\(layer)@2x.png" : "\(layer).png"
            let w = width * scale
            let h = height * scale
            if layer == "Back" {
                try saveOpaquePNG(width: w, height: h, to: imageset.appendingPathComponent(filename)) { size in
                    drawBackdropGradient(in: NSRect(origin: .zero, size: size))
                }
            } else {
                try saveTransparentPNG(width: w, height: h, to: imageset.appendingPathComponent(filename)) { size in
                    drawMiruMark(in: size, fontFraction: 0.44, shadowStrength: 0.34)
                }
            }
            entries.append(["filename": filename, "idiom": "tv", "scale": "\(scale)x"])
        }
        try writeJSON([
            "images": entries,
            "info": ["author": "xcode", "version": 1]
        ], to: imageset.appendingPathComponent("Contents.json"))
    }
}

try buildIconStack(name: "App Icon", width: 400, height: 240, include2x: true)
try buildIconStack(name: "App Icon - App Store", width: 1280, height: 768, include2x: false)

func buildTopShelfSet(name: String, width: Int, height: Int) throws {
    let setDir = brand.appendingPathComponent("\(name).imageset")
    var entries: [[String: Any]] = []
    for scale in [1, 2] {
        let filename = scale == 2 ? "top-shelf@2x.png" : "top-shelf.png"
        let w = width * scale
        let h = height * scale
        try saveOpaquePNG(width: w, height: h, to: setDir.appendingPathComponent(filename)) { size in
            drawBackdropGradient(in: NSRect(origin: .zero, size: size), atmospheric: true)
            drawMiruMark(in: size, fontFraction: 0.24, alpha: 0.22, shadowStrength: 0.18)
        }
        entries.append(["filename": filename, "idiom": "tv", "scale": "\(scale)x"])
    }
    try writeJSON([
        "images": entries,
        "info": ["author": "xcode", "version": 1]
    ], to: setDir.appendingPathComponent("Contents.json"))
}

try buildTopShelfSet(name: "Top Shelf Image", width: 1920, height: 720)
try buildTopShelfSet(name: "Top Shelf Image Wide", width: 2320, height: 720)
print("Generated macOS icon and tvOS Brand Assets.")
