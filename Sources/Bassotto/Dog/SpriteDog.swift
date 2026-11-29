import AppKit
import QuartzCore

/// The illustrated dog. Each pose is two images: a LINE layer (outline, eyes, nose) and a
/// FILL mask painted with the coat colour, so one set of drawings works for every coat.
/// Pose swaps, the wag, the Zzz and the focus bar are Core Animation: ~0% CPU.
final class SpriteDog: NSView {
    enum Pose: String, CaseIterable { case awake, blink, asleep, tail, typeLeft = "type-left", typeRight = "type-right", tired, yawn }

    /// Size at scale 1 (points). Sprites are 720×288 px, sharp up to scale 2 on Retina.
    static let baseSize = CGSize(width: 180, height: 94)
    static let barHeight: CGFloat = 18

    static func canvas(scale: CGFloat) -> CGSize {
        CGSize(width: baseSize.width * scale + 40, height: baseSize.height * scale + barHeight + 8 + 44)
    }

    let scale: CGFloat
    var size: CGSize { CGSize(width: Self.baseSize.width * scale, height: Self.baseSize.height * scale) }
    var barArea: CGFloat { Self.barHeight + 8 }

    /// A click without dragging (fired after the double-click interval, so it never doubles up).
    var onClick: () -> Void = {}
    /// Two quick clicks: the quick menu.
    var onDoubleClick: () -> Void = {}
    /// Dragging moves the whole window; called with the drag delta, then once when released.
    var onDrag: (CGSize) -> Void = { _ in }
    var onDragEnd: () -> Void = {}

    private let body = CALayer()
    private let fill = CALayer()
    private let fillMask = CALayer()
    private let line = CALayer()
    private let accessory = CALayer()
    private var pendingClick: DispatchWorkItem?
    private let bar = CALayer()
    private let barFill = CALayer()
    private let ringTrack = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let barText = CATextLayer()
    private let bubble = CALayer()
    private let bubbleText = CATextLayer()
    private var images: [Pose: (line: CGImage, fill: CGImage)] = [:]
    private var zzz: [CATextLayer] = []
    private(set) var pose: Pose = .awake
    /// The pose he rests in between little actions (.tired when it's getting late).
    var restPose: Pose = .awake {
        didSet { if pose == oldValue { show(restPose) } }
    }
    private var dragStart: NSPoint?
    private var dragged = false

    private static let ink = CGColor(srgbRed: 0.20, green: 0.19, blue: 0.19, alpha: 1)

    init(scale: CGFloat) {
        self.scale = scale
        let canvas = Self.canvas(scale: scale)
        super.init(frame: CGRect(origin: .zero, size: canvas))
        wantsLayer = true
        layer?.backgroundColor = .clear
        for pose in Pose.allCases {
            if let l = Self.image("\(pose.rawValue)-line"), let f = Self.image("\(pose.rawValue)-fill") { images[pose] = (l, f) }
        }
        body.bounds = CGRect(origin: .zero, size: size)
        body.anchorPoint = CGPoint(x: 0.5, y: 0)
        body.position = CGPoint(x: canvas.width / 2, y: barArea)
        for l in [fill, fillMask, line] { l.frame = CGRect(origin: .zero, size: size); l.contentsGravity = .resizeAspect }
        fill.mask = fillMask
        body.addSublayer(fill)
        body.addSublayer(line)
        accessory.frame = CGRect(origin: .zero, size: size)
        accessory.contentsGravity = .resizeAspect
        body.addSublayer(accessory)
        layer?.addSublayer(body)
        buildFocusBar(width: max(140, size.width - 16), canvasWidth: canvas.width)
        buildBubble()
        show(.awake)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func image(_ name: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Sprites"),
              let img = NSImage(contentsOf: url) else { return nil }
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    // MARK: Mouse: click vs drag

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Only the dog takes clicks; the empty space around him falls through.
    override func hitTest(_ point: NSPoint) -> NSView? {
        body.frame.insetBy(dx: 6, dy: 2).contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = NSEvent.mouseLocation
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let now = NSEvent.mouseLocation
        let delta = CGSize(width: now.x - start.x, height: now.y - start.y)
        if !dragged, hypot(delta.width, delta.height) < 3 { return }
        dragged = true
        dragStart = now
        onDrag(delta)
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        if dragged { onDragEnd(); return }
        pendingClick?.cancel()
        if event.clickCount >= 2 {
            onDoubleClick()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.onClick() }
        pendingClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    /// His head, in screen coordinates (where the quick menu fans out from).
    var headOnScreen: CGPoint? {
        guard let window else { return nil }
        let p = CGPoint(x: body.frame.minX + size.width * 0.24, y: body.frame.maxY - 4)
        return window.convertPoint(toScreen: convert(p, to: nil))
    }

    /// Something to wear, drawn over every pose except sleeping (nil = nothing).
    func setAccessory(_ name: String?) {
        let image = name.flatMap { Self.image("acc-\($0)") }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        accessory.contents = image
        accessory.isHidden = image == nil || pose == .asleep
        CATransaction.commit()
    }

    override func resetCursorRects() { addCursorRect(body.frame, cursor: .openHand) }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        [body, fill, fillMask, line, accessory, bar, barFill, ringTrack, ring, barText, bubble, bubbleText].forEach { $0.contentsScale = s }
        zzz.forEach { $0.contentsScale = s }
    }

    // MARK: Poses

    func show(_ pose: Pose) {
        guard let img = images[pose] else { return }
        self.pose = pose
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.contents = img.line
        fillMask.contents = img.fill
        accessory.isHidden = accessory.contents == nil || pose == .asleep
        CATransaction.commit()
    }

    func setCoat(_ color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.backgroundColor = color
        CATransaction.commit()
    }

    /// A few quick swishes of the tail (only while he's awake and still).
    func wag(times: Int = 3) {
        guard images[.tail] != nil else { return }
        for i in 0..<(times * 2) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.17 * Double(i)) { [weak self] in
                guard let self, self.pose == self.restPose || self.pose == .tail else { return }
                self.show(i % 2 == 0 ? .tail : self.restPose)
            }
        }
    }

    /// Slow breathing while he sleeps: a tiny stretch anchored at the Dock.
    func breathe(_ on: Bool) {
        if on {
            let b = CABasicAnimation(keyPath: "transform.scale.y")
            b.fromValue = 1; b.toValue = 1.035
            b.duration = 1.8; b.autoreverses = true; b.repeatCount = .infinity
            b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            body.add(b, forKey: "breathe")
        } else {
            body.removeAnimation(forKey: "breathe")
        }
    }

    // MARK: Focus bar: a pill under him with a draining fill, a ring that empties, and the time

    private func buildFocusBar(width: CGFloat, canvasWidth: CGFloat) {
        let h = Self.barHeight
        bar.frame = CGRect(x: (canvasWidth - width) / 2, y: 3, width: width, height: h)
        bar.cornerRadius = h / 2
        bar.backgroundColor = CGColor(gray: 1, alpha: 0.94)
        bar.borderColor = Self.ink
        bar.borderWidth = 1.5
        bar.masksToBounds = true
        bar.isHidden = true

        barFill.anchorPoint = .zero
        barFill.frame = bar.bounds
        barFill.backgroundColor = CGColor(srgbRed: 0.20, green: 0.19, blue: 0.19, alpha: 0.12)
        bar.addSublayer(barFill)

        // Ring ("deloading" clock) at the left of the pill.
        let d: CGFloat = h - 6
        let ringRect = CGRect(x: 5, y: 3, width: d, height: d)
        let path = CGPath(ellipseIn: CGRect(origin: .zero, size: ringRect.size).insetBy(dx: 1.2, dy: 1.2), transform: nil)
        for r in [ringTrack, ring] {
            r.frame = ringRect
            r.path = path
            r.fillColor = nil
            r.lineWidth = 2.4
            r.lineCap = .round
        }
        ringTrack.strokeColor = CGColor(srgbRed: 0.20, green: 0.19, blue: 0.19, alpha: 0.15)
        ring.strokeColor = Self.ink
        // Start at 12 o'clock and empty clockwise.
        ring.transform = CATransform3DConcat(CATransform3DMakeRotation(.pi / 2, 0, 0, 1), CATransform3DMakeScale(-1, 1, 1))
        bar.addSublayer(ringTrack)
        bar.addSublayer(ring)

        barText.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        barText.fontSize = 11
        barText.foregroundColor = Self.ink
        barText.alignmentMode = .center
        barText.frame = CGRect(x: 0, y: (h - 14) / 2, width: width, height: 14)
        bar.addSublayer(barText)
        layer?.addSublayer(bar)
    }

    /// Shows the bar and lets Core Animation empty the fill and the ring over `remaining` seconds.
    func showFocusBar(total: TimeInterval, remaining: TimeInterval) {
        bar.isHidden = false
        let fraction = CGFloat(remaining / max(total, 1))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        barFill.bounds.size.width = 0
        ring.strokeEnd = 0
        CATransaction.commit()

        let drain = CABasicAnimation(keyPath: "bounds.size.width")
        drain.fromValue = bar.bounds.width * fraction
        drain.toValue = 0
        drain.duration = remaining
        drain.timingFunction = CAMediaTimingFunction(name: .linear)
        barFill.add(drain, forKey: "drain")

        let unwind = CABasicAnimation(keyPath: "strokeEnd")
        unwind.fromValue = fraction
        unwind.toValue = 0
        unwind.duration = remaining
        unwind.timingFunction = CAMediaTimingFunction(name: .linear)
        ring.add(unwind, forKey: "unwind")
    }

    /// The time left, written inside the bar ("24:12").
    func setFocusText(_ text: String) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        barText.string = text
        CATransaction.commit()
    }

    func hideFocusBar() {
        barFill.removeAnimation(forKey: "drain")
        ring.removeAnimation(forKey: "unwind")
        bar.isHidden = true
    }

    // MARK: Bubble

    private func buildBubble() {
        bubble.backgroundColor = CGColor(gray: 1, alpha: 0.96)
        bubble.borderColor = Self.ink
        bubble.borderWidth = 1.5
        bubble.cornerRadius = 10
        bubbleText.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        bubbleText.fontSize = 12
        bubbleText.foregroundColor = Self.ink
        bubbleText.alignmentMode = .center
        bubble.addSublayer(bubbleText)
        bubble.opacity = 0
        layer?.addSublayer(bubble)
    }

    /// A short message above his head, fading out after `seconds`.
    func say(_ text: String, seconds: TimeInterval = 2.5) {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let width = (text as NSString).size(withAttributes: [.font: font]).width + 18
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bubble.frame = CGRect(x: body.frame.minX + size.width * 0.28 - width / 2, y: body.frame.maxY + 4, width: width, height: 22)
        bubbleText.string = text
        bubbleText.frame = CGRect(x: 0, y: 3, width: width, height: 16)
        CATransaction.commit()
        bubble.removeAllAnimations()
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.08, 0.85, 1]
        fade.duration = seconds
        bubble.add(fade, forKey: "say")
    }

    /// Zs drifting up from his head while he sleeps.
    func showZzz(_ on: Bool) {
        zzz.forEach { $0.removeFromSuperlayer() }
        zzz.removeAll()
        guard on else { return }
        let head = CGPoint(x: body.frame.minX + size.width * 0.28, y: body.frame.maxY - 6)
        for i in 0..<3 {
            let z = CATextLayer()
            z.string = "z"
            z.font = NSFont.systemFont(ofSize: 14, weight: .heavy)
            z.fontSize = 14
            z.foregroundColor = Self.ink
            z.alignmentMode = .center
            z.contentsScale = window?.backingScaleFactor ?? 2
            z.bounds = CGRect(x: 0, y: 0, width: 16, height: 18)
            z.position = head
            z.opacity = 0
            layer?.addSublayer(z)
            zzz.append(z)
            let rise = CABasicAnimation(keyPath: "position")
            rise.fromValue = NSValue(point: head)
            rise.toValue = NSValue(point: CGPoint(x: head.x + 22, y: head.y + 30))
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.6; grow.toValue = 1.2
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]; fade.keyTimes = [0, 0.15, 0.7, 1]
            let group = CAAnimationGroup()
            group.animations = [rise, grow, fade]
            group.duration = 3
            group.repeatCount = .infinity
            group.beginTime = CACurrentMediaTime() + Double(i)
            z.add(group, forKey: "zzz")
        }
    }
}

/// Coat colours for the fill layer.
enum Coat: String, CaseIterable, Identifiable {
    case cream, red, chocolate, black, dapple
    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var color: CGColor {
        switch self {
        case .cream: CGColor(srgbRed: 0.953, green: 0.906, blue: 0.827, alpha: 1)
        case .red: CGColor(srgbRed: 0.82, green: 0.52, blue: 0.30, alpha: 1)
        case .chocolate: CGColor(srgbRed: 0.50, green: 0.34, blue: 0.25, alpha: 1)
        case .black: CGColor(srgbRed: 0.36, green: 0.33, blue: 0.32, alpha: 1)
        case .dapple: CGColor(srgbRed: 0.72, green: 0.64, blue: 0.58, alpha: 1)
        }
    }
}
