import AppKit
import QuartzCore

/// The illustrated dog. Each pose is two images: a LINE layer (outline, eyes, nose) and a
/// FILL mask painted with the coat colour, so one set of drawings works for every coat.
/// Pose swaps, the hop, the wag, the Zzz and the focus bar are Core Animation: ~0% CPU.
final class SpriteDog: NSView {
    enum Pose: String, CaseIterable { case awake, blink, asleep, tail, typeLeft = "type-left", typeRight = "type-right" }

    static let size = CGSize(width: 180, height: 72)       // points; sprites are 2× (360×144 px)
    static let barArea: CGFloat = 20                       // room under him for the focus bar
    static let canvas = CGSize(width: size.width + 40, height: size.height + barArea + 44)

    /// A click without dragging.
    var onClick: () -> Void = {}
    /// Dragging moves the whole window; called with the drag delta, then once when released.
    var onDrag: (CGSize) -> Void = { _ in }
    var onDragEnd: () -> Void = {}

    private let body = CALayer()
    private let fill = CALayer()
    private let fillMask = CALayer()
    private let line = CALayer()
    private let barTrack = CALayer()
    private let barFill = CALayer()
    private let barText = CATextLayer()
    private let bubble = CALayer()
    private let bubbleText = CATextLayer()
    private var images: [Pose: (line: CGImage, fill: CGImage)] = [:]
    private var zzz: [CATextLayer] = []
    private(set) var pose: Pose = .awake
    private var dragStart: NSPoint?
    private var dragged = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .clear
        for pose in Pose.allCases {
            if let l = Self.image("\(pose.rawValue)-line"), let f = Self.image("\(pose.rawValue)-fill") { images[pose] = (l, f) }
        }
        body.bounds = CGRect(origin: .zero, size: Self.size)
        body.anchorPoint = CGPoint(x: 0.5, y: 0)
        body.position = CGPoint(x: frame.width / 2, y: Self.barArea)
        for l in [fill, fillMask, line] { l.frame = CGRect(origin: .zero, size: Self.size); l.contentsGravity = .resizeAspect }
        fill.mask = fillMask
        body.addSublayer(fill)
        body.addSublayer(line)
        layer?.addSublayer(body)

        // Focus bar: a pill as wide as the dog, the time left written inside, the filling
        // emptying as time passes.
        let barWidth = Self.size.width - 16
        barTrack.frame = CGRect(x: (frame.width - barWidth) / 2, y: 2, width: barWidth, height: 16)
        barTrack.cornerRadius = 8
        barTrack.backgroundColor = CGColor(gray: 1, alpha: 0.92)
        barTrack.borderColor = CGColor(srgbRed: 0.20, green: 0.19, blue: 0.19, alpha: 1)
        barTrack.borderWidth = 1.5
        barTrack.masksToBounds = true
        barFill.anchorPoint = .zero
        barFill.frame = barTrack.bounds
        barFill.backgroundColor = CGColor(srgbRed: 0.20, green: 0.19, blue: 0.19, alpha: 0.22)
        barTrack.addSublayer(barFill)
        barText.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
        barText.fontSize = 10.5
        barText.foregroundColor = CGColor(srgbRed: 0.20, green: 0.19, blue: 0.19, alpha: 1)
        barText.alignmentMode = .center
        barText.frame = CGRect(x: 0, y: 1.5, width: barWidth, height: 13)
        barTrack.addSublayer(barText)
        barTrack.isHidden = true
        layer?.addSublayer(barTrack)

        // Speech bubble above his head.
        bubble.backgroundColor = CGColor(gray: 1, alpha: 0.96)
        bubble.borderColor = CGColor(srgbRed: 0.20, green: 0.19, blue: 0.19, alpha: 1)
        bubble.borderWidth = 1.5
        bubble.cornerRadius = 10
        bubbleText.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        bubbleText.fontSize = 12
        bubbleText.foregroundColor = CGColor(srgbRed: 0.20, green: 0.19, blue: 0.19, alpha: 1)
        bubbleText.alignmentMode = .center
        bubble.addSublayer(bubbleText)
        bubble.opacity = 0
        layer?.addSublayer(bubble)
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
        if dragged { onDragEnd() } else { onClick() }
        dragStart = nil
    }

    override func resetCursorRects() { addCursorRect(body.frame, cursor: .openHand) }

    // MARK: Appearance

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        [body, fill, fillMask, line, barTrack, barFill, barText, bubble, bubbleText].forEach { $0.contentsScale = s }
        zzz.forEach { $0.contentsScale = s }
    }

    func show(_ pose: Pose) {
        guard let img = images[pose] else { return }
        self.pose = pose
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.contents = img.line
        fillMask.contents = img.fill
        CATransaction.commit()
    }

    func setCoat(_ color: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.backgroundColor = color
        CATransaction.commit()
    }

    func hop() {
        let jump = CASpringAnimation(keyPath: "position.y")
        jump.fromValue = Self.barArea + 10
        jump.toValue = Self.barArea
        jump.damping = 9
        jump.initialVelocity = 2
        jump.duration = jump.settlingDuration
        body.add(jump, forKey: "hop")
    }

    /// A few quick swishes of the tail (only while he's awake and still).
    func wag(times: Int = 3, then restore: Pose = .awake) {
        guard images[.tail] != nil else { return }
        for i in 0..<(times * 2) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.17 * Double(i)) { [weak self] in
                guard let self, self.pose == .awake || self.pose == .tail else { return }
                self.show(i % 2 == 0 ? .tail : restore)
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

    // MARK: Focus bar

    /// Shows the bar full and lets Core Animation empty it over `remaining` seconds.
    func showFocusBar(total: TimeInterval, remaining: TimeInterval) {
        barTrack.isHidden = false
        let full = barTrack.bounds.width
        let start = full * CGFloat(remaining / max(total, 1))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        barFill.bounds.size.width = 0
        CATransaction.commit()
        let drain = CABasicAnimation(keyPath: "bounds.size.width")
        drain.fromValue = start
        drain.toValue = 0
        drain.duration = remaining
        drain.timingFunction = CAMediaTimingFunction(name: .linear)
        barFill.add(drain, forKey: "drain")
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
        barTrack.isHidden = true
    }

    // MARK: Bubble

    /// A short message above his head, fading out after `seconds`.
    func say(_ text: String, seconds: TimeInterval = 2.5) {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let width = (text as NSString).size(withAttributes: [.font: font]).width + 18
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bubble.frame = CGRect(x: body.frame.minX + 40 - width / 2 + 20, y: body.frame.maxY + 4, width: width, height: 22)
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
        let head = CGPoint(x: body.frame.minX + 50, y: body.frame.maxY - 6)
        for i in 0..<3 {
            let z = CATextLayer()
            z.string = "z"
            z.font = NSFont.systemFont(ofSize: 14, weight: .heavy)
            z.fontSize = 14
            z.foregroundColor = CGColor(srgbRed: 0.20, green: 0.19, blue: 0.19, alpha: 1)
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
