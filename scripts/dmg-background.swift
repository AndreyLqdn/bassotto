#!/usr/bin/env swift
// Draws the Bassotto DMG window background.
//   swift scripts/dmg-background.swift <out@1x.png> <out@2x.png>
// 640×400 pt: soft cream gradient, a hand-drawn dashed arrow from the app icon
// (centre x=160) to the Applications folder (centre x=480), and one quiet line of text.
import AppKit

let size = CGSize(width: 640, height: 400)
let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: dmg-background.swift <out@1x.png> <out@2x.png>\n".data(using: .utf8)!)
    exit(2)
}

let ink = NSColor(srgbRed: 0.42, green: 0.33, blue: 0.27, alpha: 0.85)
let softInk = NSColor(srgbRed: 0.42, green: 0.33, blue: 0.27, alpha: 0.65)

func draw() {
    // Background: cream, a touch warmer at the bottom.
    let gradient = NSGradient(colors: [
        NSColor(srgbRed: 0.992, green: 0.976, blue: 0.949, alpha: 1),
        NSColor(srgbRed: 0.965, green: 0.925, blue: 0.862, alpha: 1),
    ])!
    gradient.draw(in: CGRect(origin: .zero, size: size), angle: -90)

    // A faint glow behind each icon slot (Finder y=190 from the top → Cocoa y=210).
    for x in [160.0, 480.0] {
        let glow = NSGradient(colors: [NSColor(white: 1, alpha: 0.55), NSColor(white: 1, alpha: 0)])!
        glow.draw(fromCenter: CGPoint(x: x, y: 210), radius: 0, toCenter: CGPoint(x: x, y: 210), radius: 105, options: [])
    }

    // Hand-drawn arrow: a gentle arc with a little wobble, dashed, round caps.
    let start = CGPoint(x: 248, y: 214), end = CGPoint(x: 388, y: 214)
    let arc = NSBezierPath()
    arc.move(to: start)
    arc.curve(to: end, controlPoint1: CGPoint(x: 290, y: 252), controlPoint2: CGPoint(x: 346, y: 250))
    arc.lineWidth = 3.2
    arc.lineCapStyle = .round
    arc.lineJoinStyle = .round
    arc.setLineDash([9, 8], count: 2, phase: 0)
    ink.setStroke()
    arc.stroke()

    // Arrowhead: two slightly uneven strokes, like a pen flick.
    let head = NSBezierPath()
    head.move(to: CGPoint(x: end.x - 15, y: end.y + 9))
    head.curve(to: end, controlPoint1: CGPoint(x: end.x - 8, y: end.y + 6), controlPoint2: CGPoint(x: end.x - 3, y: end.y + 3))
    head.move(to: CGPoint(x: end.x - 3, y: end.y + 17))
    head.curve(to: end, controlPoint1: CGPoint(x: end.x - 2, y: end.y + 11), controlPoint2: CGPoint(x: end.x - 1, y: end.y + 5))
    head.lineWidth = 3.4
    head.lineCapStyle = .round
    ink.setStroke()
    head.stroke()

    // Caption.
    let font = NSFont.systemFont(ofSize: 15, weight: .medium)
    let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 15) } ?? font
    let para = NSMutableParagraphStyle()
    para.alignment = .center
    let caption = NSAttributedString(string: "Drag Bassotto to Applications", attributes: [
        .font: rounded, .foregroundColor: softInk, .paragraphStyle: para, .kern: 0.2,
    ])
    caption.draw(in: CGRect(x: 0, y: 52, width: size.width, height: 22))

    // A tiny paw under the caption.
    softInk.withAlphaComponent(0.35).setFill()
    let paw = CGPoint(x: size.width / 2, y: 34)
    NSBezierPath(ovalIn: CGRect(x: paw.x - 5, y: paw.y - 4, width: 10, height: 8)).fill()
    for (dx, dy) in [(-7.0, 5.0), (-2.5, 8.5), (2.5, 8.5), (7.0, 5.0)] {
        NSBezierPath(ovalIn: CGRect(x: paw.x + dx - 2, y: paw.y + dy - 2, width: 4, height: 4)).fill()
    }
}

func render(scale: CGFloat, to path: String) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { throw NSError(domain: "dmg-background", code: 1) }
    rep.size = size // point size → 72 / 144 dpi, which tiffutil -cathidpicheck relies on
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    draw()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "dmg-background", code: 2) }
    try png.write(to: URL(fileURLWithPath: path))
}

do {
    try render(scale: 1, to: args[1])
    try render(scale: 2, to: args[2])
} catch {
    FileHandle.standardError.write("dmg-background: \(error)\n".data(using: .utf8)!)
    exit(1)
}
