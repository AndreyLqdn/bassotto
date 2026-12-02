import AppKit
import SwiftUI

/// Choose how your photo sits in the circle: drag to move it, slide (or pinch) to zoom.
/// Save makes a 256 × 256 JPEG of what's inside the circle.
struct AvatarCropper: View {
    let image: NSImage
    let onSave: (Data) -> Void
    let onCancel: () -> Void

    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero
    @State private var pinchStart: CGFloat?

    private let diameter: CGFloat = 240

    private var pixelSize: CGSize {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image.size }
        return CGSize(width: cg.width, height: cg.height)
    }

    /// Points on screen per image pixel at the current zoom (the image always fills the circle).
    private var scale: CGFloat { diameter / min(pixelSize.width, pixelSize.height) * zoom }

    var body: some View {
        VStack(spacing: 18) {
            Text("Move and zoom your photo").font(.headline)
            ZStack {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: pixelSize.width * scale, height: pixelSize.height * scale)
                    .offset(offset)
                // Dim everything outside the circle, like Apple's photo picker.
                let w = diameter + 80, h = diameter + 40
                Path { p in
                    p.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                    p.addEllipse(in: CGRect(x: (w - diameter) / 2, y: (h - diameter) / 2, width: diameter, height: diameter))
                }
                .fill(.black.opacity(0.5), style: FillStyle(eoFill: true))
                .frame(width: w, height: h)
                .allowsHitTesting(false)
                Circle()
                    .strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                    .frame(width: diameter, height: diameter)
                    .allowsHitTesting(false)
            }
            .frame(width: diameter + 80, height: diameter + 40)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { v in
                        offset = clamped(CGSize(width: dragStart.width + v.translation.width,
                                                height: dragStart.height + v.translation.height))
                    }
                    .onEnded { _ in dragStart = offset }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { v in
                        if pinchStart == nil { pinchStart = zoom }
                        zoom = min(max((pinchStart ?? 1) * v.magnification, 1), 5)
                        offset = clamped(offset); dragStart = offset
                    }
                    .onEnded { _ in pinchStart = nil }
            )
            .background(Color.black.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                Image(systemName: "photo").font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { zoom }, set: { zoom = $0; offset = clamped(offset); dragStart = offset }), in: 1...5)
                Image(systemName: "photo").font(.title3).foregroundStyle(.secondary)
            }
            .frame(width: diameter + 40)

            HStack {
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { if let jpeg = render() { onSave(jpeg) } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .frame(width: diameter + 80)
        }
        .padding(22)
    }

    /// Keeps the circle covered by the photo (no empty corners).
    private func clamped(_ o: CGSize) -> CGSize {
        let maxX = max(0, (pixelSize.width * scale - diameter) / 2)
        let maxY = max(0, (pixelSize.height * scale - diameter) / 2)
        return CGSize(width: min(max(o.width, -maxX), maxX), height: min(max(o.height, -maxY), maxY))
    }

    /// The part of the photo inside the circle, as a 256 px square JPEG.
    private func render() -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = diameter / scale
        let center = CGPoint(x: pixelSize.width / 2 - offset.width / scale, y: pixelSize.height / 2 - offset.height / scale)
        let crop = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side).integral
        guard let piece = cg.cropping(to: crop),
              let ctx = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(piece, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }
}
