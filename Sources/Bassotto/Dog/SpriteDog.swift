import AppKit
import CoreImage
import QuartzCore

/// The illustrated dog. Each pose is two images: a LINE layer (outline, eyes, nose) and a
/// FILL mask painted with the coat colour, so one set of drawings works for every coat.
/// Pose swaps, the wag, the Zzz and the focus bar are Core Animation: ~0% CPU.
final class SpriteDog: NSView {
    enum Pose: String, CaseIterable { case awake, blink, asleep, tail, typeLeft = "type-left", typeRight = "type-right", tired, yawn
        case tiredTypeLeft = "tired-type-left", tiredTypeRight = "tired-type-right", tiredTail = "tired-tail"
        /// A little sad (he knows it's bedtime).
        case sad
    }

    /// His face for the moment. When tired, every pose keeps the sleepy face (typing, wagging…).
    enum Mood { case normal, tired }

    /// Size at scale 1 (points). Sprites are 720×288 px, sharp up to scale 2 on Retina.
    static let baseSize = CGSize(width: 180, height: 94)
    static let barHeight: CGFloat = 24

    static func canvas(scale: CGFloat) -> CGSize {
        CGSize(width: baseSize.width * scale + 40, height: baseSize.height * scale + barHeight + 8 + 44)
    }

    let scale: CGFloat
    var size: CGSize { CGSize(width: Self.baseSize.width * scale, height: Self.baseSize.height * scale) }
    var barArea: CGFloat { Self.barHeight + 8 }
    /// The drawings keep ~10.5% empty space under the paws (room for the bandana), so the pill
    /// is raised into it to sit just under his paws.
    var pillY: CGFloat { max(2, barArea + size.height * 0.105 - Self.barHeight - 3).rounded() }

    /// A click without dragging (fired after the double-click interval, so it never doubles up).
    var onClick: () -> Void = {}
    /// Two quick clicks.
    var onDoubleClick: () -> Void = {}
    /// A click on the heart or the polaroid he's holding.
    var onBadgeClick: () -> Void = {}
    /// A click on the pill under him (timer / one thing): the status popover.
    var onBarClick: () -> Void = {}
    /// Calmer: no pulsing, swinging or floating hearts.
    var reduceMotion = false
    var mood: Mood = .normal {
        didSet { if mood != oldValue { show(pose) } }
    }
    /// Dragging moves the whole window; called with the drag delta, then once when released.
    var onDrag: (CGSize) -> Void = { _ in }
    var onDragEnd: () -> Void = {}

    private let body = CALayer()
    private let fill = CALayer()
    private let fillMask = CALayer()
    private let line = CALayer()
    private let accessory = CALayer()
    private let thought = CALayer()          // bubbles + hearts above his head
    private let polaroid = CALayer()
    private let polaroidPhoto = CALayer()
    private let muzzle = CALayer()           // his mouth drawn again over the polaroid's top edge
    private let muzzleFill = CALayer()
    private let muzzleFillMask = CALayer()
    private let muzzleLine = CALayer()
    private var downOnBadge = false
    private var downOnBar = false
    /// Frosted-glass backgrounds (the same material as Apple's popovers) for the pill and the bubble.
    private let barGlass = NSVisualEffectView()
    private let barHost = NSView()
    private let bubbleGlass = NSVisualEffectView()
    private let bubbleHost = NSView()
    private var pendingClick: DispatchWorkItem?
    private let bar = CALayer()
    private let barFill = CALayer()
    private let ringTrack = CAShapeLayer()
    private let ring = CAShapeLayer()
    /// The badge's text and icon are real AppKit views (system font, label colours, SF Symbols)
    /// so they line up exactly like Apple's own badges.
    private let barLabel = NSTextField(labelWithString: "")
    private let barIcon = NSImageView()
    private var barString = ""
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
        buildBadges()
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
        let p = convert(point, from: superview)
        if badgeHit(p) { return self }
        if !barGlass.isHidden, barGlass.frame.contains(p) { return self }
        return body.frame.insetBy(dx: 6, dy: 2).contains(p) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = NSEvent.mouseLocation
        dragged = false
        let p = convert(event.locationInWindow, from: nil)
        downOnBadge = badgeHit(p)
        downOnBar = !downOnBadge && !barGlass.isHidden && barGlass.frame.contains(p)
    }

    private func badgeHit(_ p: CGPoint) -> Bool {
        (!thought.isHidden && thought.frame.insetBy(dx: -4, dy: -4).contains(p))
            || (!polaroid.isHidden && body.convert(polaroid.frame, to: layer).insetBy(dx: -4, dy: -4).contains(p))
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
        if downOnBadge { downOnBadge = false; onBadgeClick(); return }
        if downOnBar { downOnBar = false; onBarClick(); return }
        if event.clickCount >= 2 {
            onDoubleClick()
            return
        }
        // Wait a moment for a possible second click, but never the whole system double-click
        // interval (up to 5 s with a slow setting): the menu felt like it hadn't heard her, she
        // clicked again, and that second click became a double-click (focus) instead of the menu.
        // A double-click that comes after the menu opened still works (it closes the menu).
        let work = DispatchWorkItem { [weak self] in self?.onClick() }
        pendingClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + min(NSEvent.doubleClickInterval, Self.clickDelay), execute: work)
    }

    /// How long a single click waits for a possible second one.
    private static let clickDelay: TimeInterval = 0.28

    /// His head, in screen coordinates (where the quick menu fans out from).
    /// Where his drawing sits inside this view.
    var bodyFrame: CGRect { body.frame }

    /// The middle of him, just above his back, on screen (where the quick menu fans out from).
    var topCenterOnScreen: CGPoint? {
        guard let window else { return nil }
        // The drawing's visual middle is a little left of the frame's (his head is on the left).
        let p = CGPoint(x: body.frame.midX - size.width * 0.06, y: body.frame.maxY - size.height * 0.15)
        return window.convertPoint(toScreen: convert(p, to: nil))
    }

    /// A tiny spot just above his head, centred on him, in this view (where the timer popover points).
    var popoverRect: CGRect { CGRect(x: body.frame.midX - 1, y: body.frame.maxY - size.height * 0.17, width: 2, height: 2) }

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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyGlassColors()
    }

    /// System label colours inside the glass, resolved for the current appearance.
    private func applyGlassColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bubbleText.foregroundColor = NSColor.labelColor.cgColor
            ringTrack.strokeColor = NSColor.quaternaryLabelColor.cgColor
            for glass in [barGlass, bubbleGlass] { glass.layer?.borderColor = NSColor.separatorColor.cgColor }
        }
    }

    /// The pill under him (anchor for the status popover).
    var barAnchor: NSView { barGlass }

    /// The pill and its glass appear and disappear together.
    private func setBarVisible(_ visible: Bool) {
        barGlass.isHidden = !visible
        bar.isHidden = !visible
    }

    private static func makeGlass(_ glass: NSVisualEffectView, host: NSView, content: CALayer, radius: CGFloat) {
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = radius
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 0.5
        host.wantsLayer = true
        host.layer?.addSublayer(content)
        glass.addSubview(host)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        [body, fill, fillMask, line, accessory, thought, polaroid, polaroidPhoto, muzzle, muzzleFill, muzzleFillMask, muzzleLine, bar, barFill, ringTrack, ring, bubble, bubbleText].forEach { $0.contentsScale = s }
        zzz.forEach { $0.contentsScale = s }
    }

    // MARK: Poses

    func show(_ pose: Pose) {
        guard let img = images[drawn(pose)] ?? images[pose] else { return }
        self.pose = pose
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.contents = img.line
        fillMask.contents = img.fill
        muzzleLine.contents = img.line
        muzzleFillMask.contents = img.fill
        accessory.isHidden = accessory.contents == nil || pose == .asleep
        CATransaction.commit()
    }

    private var hiddenBefore: (thought: Bool, polaroid: Bool) = (true, true)

    /// Hides him (and what he's holding) for the poof, or brings him back.
    func setTucked(_ tucked: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if tucked {
            hiddenBefore = (thought.isHidden, polaroid.isHidden)
            body.isHidden = true
            thought.isHidden = true
            setBarVisible(false)
            bubbleGlass.layer?.removeAllAnimations()
        } else {
            body.isHidden = false
            thought.isHidden = hiddenBefore.thought
        }
        CATransaction.commit()
    }

    /// POOF! A cartoon smoke cloud in his line-art style (white puffs, charcoal outline,
    /// a few speed lines). At its fullest he vanishes (or appears), then it swells and
    /// dissolves. `done` runs when the cloud is gone (~0.75 s).
    func poof(appearing: Bool, done: @escaping @MainActor () -> Void) {
        let k = min(scale, 1.4)
        let center = CGPoint(x: body.frame.midX, y: body.frame.minY + size.height * 0.42)
        let cloud = CALayer()
        cloud.frame = bounds
        layer?.addSublayer(cloud)

        // Puffs spread over his whole body: (x offset, y offset, radius), in points at scale 1.
        let puffs: [(CGFloat, CGFloat, CGFloat)] = [
            (-72, -6, 17), (-50, 12, 20), (-28, -10, 22), (-4, 14, 23), (20, -8, 22), (44, 12, 20),
            (66, -4, 18), (-60, -20, 13), (-12, -24, 15), (34, -22, 14), (80, 10, 12), (-82, 10, 11),
            (0, 30, 16), (-36, 30, 13), (40, 30, 13),
        ]
        let start = CACurrentMediaTime()
        for (i, (dx, dy, r)) in puffs.enumerated() {
            let radius = r * k
            let puff = CAShapeLayer()
            puff.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            puff.position = CGPoint(x: center.x + dx * k * (size.width / 180 / k), y: center.y + dy * k)
            puff.path = CGPath(ellipseIn: puff.bounds.insetBy(dx: 1, dy: 1), transform: nil)
            puff.fillColor = CGColor(gray: 1, alpha: 1)
            puff.strokeColor = Self.ink
            puff.lineWidth = 1.8
            puff.transform = CATransform3DMakeScale(0.01, 0.01, 1)
            cloud.addSublayer(puff)

            let delay = Double(i % 5) * 0.025
            let grow = CASpringAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.01; grow.toValue = 1
            grow.damping = 11; grow.initialVelocity = 8
            grow.duration = 0.32
            grow.beginTime = start + delay
            grow.fillMode = .both
            grow.isRemovedOnCompletion = false

            let away = CAAnimationGroup()
            let swell = CABasicAnimation(keyPath: "transform.scale")
            swell.fromValue = 1; swell.toValue = 1.45
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0
            let drift = CABasicAnimation(keyPath: "position")
            drift.fromValue = NSValue(point: puff.position)
            drift.toValue = NSValue(point: CGPoint(x: puff.position.x + dx * 0.25 * k, y: puff.position.y + 10 * k + abs(dy) * 0.2 * k))
            away.animations = [swell, fade, drift]
            away.duration = 0.4
            away.beginTime = start + 0.34 + delay
            away.timingFunction = CAMediaTimingFunction(name: .easeOut)
            away.fillMode = .forwards
            away.isRemovedOnCompletion = false

            puff.add(grow, forKey: "grow")
            puff.add(away, forKey: "away")
        }

        // Speed lines bursting out (very cartoon).
        for i in 0..<10 {
            let angle = CGFloat(i) / 10 * 2 * .pi + 0.2
            let inner = CGPoint(x: center.x + cos(angle) * 62 * k * 1.3, y: center.y + sin(angle) * 34 * k)
            let outer = CGPoint(x: center.x + cos(angle) * 80 * k * 1.3, y: center.y + sin(angle) * 48 * k)
            let line = CAShapeLayer()
            let path = CGMutablePath()
            path.move(to: inner); path.addLine(to: outer)
            line.path = path
            line.strokeColor = Self.ink
            line.lineWidth = 2
            line.lineCap = .round
            line.opacity = 0
            cloud.addSublayer(line)
            let flash = CAKeyframeAnimation(keyPath: "opacity")
            flash.values = [0, 1, 1, 0]
            flash.keyTimes = [0, 0.2, 0.6, 1]
            flash.duration = 0.4
            flash.beginTime = start + 0.08
            let draw = CABasicAnimation(keyPath: "strokeStart")
            draw.fromValue = 0; draw.toValue = 0.9
            draw.duration = 0.4
            draw.beginTime = start + 0.08
            line.add(flash, forKey: "flash")
            line.add(draw, forKey: "draw")
        }

        // At the cloud's fullest: gone (or here).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.setTucked(!appearing)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            cloud.removeFromSuperlayer()
            done()
        }
    }

    /// The frame actually drawn for a pose in the current mood.
    private func drawn(_ pose: Pose) -> Pose {
        guard mood == .tired else { return pose }
        switch pose {
        case .awake, .blink: return .tired
        case .typeLeft: return images[.tiredTypeLeft] != nil ? .tiredTypeLeft : .tired
        case .typeRight: return images[.tiredTypeRight] != nil ? .tiredTypeRight : .tired
        case .tail: return images[.tiredTail] != nil ? .tiredTail : .tired
        default: return pose
        }
    }

    /// Paints the coat: a flat colour, or the spotted dapple pattern.
    func setCoat(_ coat: Coat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let pattern = coat == .dapple ? Coat.dapplePattern : nil
        for layer in [fill, muzzleFill] {
            layer.backgroundColor = coat.color
            layer.contents = pattern
            layer.contentsGravity = .resizeAspectFill
        }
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
        Self.makeGlass(barGlass, host: barHost, content: bar, radius: h / 2)
        barGlass.frame = CGRect(x: (canvasWidth - width) / 2, y: pillY, width: width, height: h)
        barHost.frame = barGlass.bounds
        bar.frame = barHost.bounds
        bar.masksToBounds = true
        addSubview(barGlass)
        setBarVisible(false)

        barFill.anchorPoint = .zero
        barFill.frame = bar.bounds
        barFill.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.16).cgColor
        bar.addSublayer(barFill)

        // Ring ("deloading" clock) at the left of the pill.
        let d: CGFloat = 15
        let ringRect = CGRect(x: 9, y: ((h - d) / 2).rounded(), width: d, height: d)
        let path = CGPath(ellipseIn: CGRect(origin: .zero, size: ringRect.size).insetBy(dx: 1.2, dy: 1.2), transform: nil)
        for r in [ringTrack, ring] {
            r.frame = ringRect
            r.path = path
            r.fillColor = nil
            r.lineWidth = 2.2
            r.lineCap = .round
        }
        ring.strokeColor = NSColor.systemOrange.cgColor
        // Start at 12 o'clock and empty clockwise.
        ring.transform = CATransform3DConcat(CATransform3DMakeRotation(.pi / 2, 0, 0, 1), CATransform3DMakeScale(-1, 1, 1))
        bar.addSublayer(ringTrack)
        bar.addSublayer(ring)

        barLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        barLabel.textColor = .labelColor
        barLabel.lineBreakMode = .byTruncatingTail
        barLabel.maximumNumberOfLines = 1
        barLabel.cell?.truncatesLastVisibleLine = true
        barGlass.addSubview(barLabel)
        barIcon.imageScaling = .scaleProportionallyDown
        barIcon.contentTintColor = .systemOrange
        barGlass.addSubview(barIcon)
        applyGlassColors()
    }

    /// Sizes the pill to its text (between a minimum and the window width).
    /// Lays the badge out like Apple's: [ring or SF Symbol] 5 pt [text], 10 pt side padding,
    /// everything centred on the pill's height.
    private func layoutBar(text: String, icon: String? = nil, ring showRing: Bool) {
        let h = Self.barHeight
        let font = barLabel.font ?? .systemFont(ofSize: 12, weight: .medium)
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let iconSize: CGFloat = 14
        let lead: CGFloat = showRing ? 9 + 15 + 6 : (icon != nil ? 10 + iconSize + 5 : 12)
        let canvasWidth = bounds.width
        // + the label's own few points of inset, so the text is never clipped.
        let width = min(max(showRing ? 110 : 60, lead + textWidth + 8 + 12), canvasWidth - 8)
        barString = text
        barLabel.stringValue = text
        let labelHeight = barLabel.intrinsicContentSize.height
        if !showRing, let icon,
           let image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
               .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold)) {
            barIcon.image = image
            barIcon.isHidden = false
        } else {
            barIcon.isHidden = true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        barGlass.frame = CGRect(x: ((canvasWidth - width) / 2).rounded(), y: pillY, width: width, height: h)
        barHost.frame = barGlass.bounds
        bar.frame = barHost.bounds
        barIcon.frame = CGRect(x: 10, y: ((h - iconSize) / 2).rounded(), width: iconSize, height: iconSize)
        barLabel.frame = CGRect(x: lead - 2, y: ((h - labelHeight) / 2).rounded(), width: width - lead - 8, height: labelHeight)
        ringTrack.isHidden = !showRing
        ring.isHidden = !showRing
        barFill.isHidden = !showRing
        barFill.frame.size.height = h
        CATransaction.commit()
    }

    /// A small pill with today's one thing, when no timer is running.
    func showNotePill(_ text: String, icon: String = "star.fill") {
        barFill.removeAnimation(forKey: "drain")
        ring.removeAnimation(forKey: "unwind")
        layoutBar(text: text, icon: icon, ring: false)
        setBarVisible(true)
    }

    /// Shows the bar and lets Core Animation empty the fill and the ring over `remaining` seconds.
    func showFocusBar(total: TimeInterval, remaining: TimeInterval) {
        layoutBar(text: barString, ring: true)
        setBarVisible(true)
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
        unwind.beginTime = CACurrentMediaTime()
        unwind.fromValue = fraction
        unwind.toValue = 0
        unwind.duration = remaining
        unwind.timingFunction = CAMediaTimingFunction(name: .linear)
        ring.add(unwind, forKey: "unwind")
    }

    /// The time left (and her one thing), written inside the bar ("24:12 · Finish the deck").
    func setFocusText(_ text: String) {
        guard barString != text || !barIcon.isHidden else { return }
        let oldWidth = barGlass.frame.width
        let drain = barFill.animation(forKey: "drain")
        layoutBar(text: text, ring: true)
        // Keep the draining fill proportional if the pill changed width.
        if barGlass.frame.width != oldWidth, drain != nil, let p = barFill.presentation() {
            let fraction = p.bounds.width / max(oldWidth, 1)
            let remaining = (ring.animation(forKey: "unwind") as? CABasicAnimation).map { a in
                max(0, a.duration - (CACurrentMediaTime() - a.beginTime))
            } ?? 0
            let d = CABasicAnimation(keyPath: "bounds.size.width")
            d.fromValue = barGlass.frame.width * fraction
            d.toValue = 0
            d.duration = remaining
            barFill.add(d, forKey: "drain")
        }
    }

    func hideFocusBar() {
        barFill.removeAnimation(forKey: "drain")
        ring.removeAnimation(forKey: "unwind")
        setBarVisible(false)
    }

    // MARK: Hearts and polaroid (something arrived for her)

    private static let heartPink = CGColor(srgbRed: 1.0, green: 0.50, blue: 0.62, alpha: 1)

    /// A plump heart in the same line-art style as the dog, centred on (0, 0), `size` wide.
    private static func heartPath(_ size: CGFloat) -> CGPath {
        let s = size
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: -0.40 * s))
        p.addCurve(to: CGPoint(x: -0.50 * s, y: 0.10 * s), control1: CGPoint(x: -0.16 * s, y: -0.27 * s), control2: CGPoint(x: -0.50 * s, y: -0.12 * s))
        p.addCurve(to: CGPoint(x: 0, y: 0.26 * s), control1: CGPoint(x: -0.50 * s, y: 0.42 * s), control2: CGPoint(x: -0.08 * s, y: 0.44 * s))
        p.addCurve(to: CGPoint(x: 0.50 * s, y: 0.10 * s), control1: CGPoint(x: 0.08 * s, y: 0.44 * s), control2: CGPoint(x: 0.50 * s, y: 0.42 * s))
        p.addCurve(to: CGPoint(x: 0, y: -0.40 * s), control1: CGPoint(x: 0.50 * s, y: -0.12 * s), control2: CGPoint(x: 0.16 * s, y: -0.27 * s))
        p.closeSubpath()
        return p
    }

    /// One heart: pink fill, charcoal outline, a little shine.
    private static func heartLayer(_ size: CGFloat) -> CAShapeLayer {
        let h = CAShapeLayer()
        h.bounds = CGRect(x: -size / 2, y: -size / 2, width: size, height: size)
        h.path = heartPath(size)
        h.fillColor = heartPink
        h.strokeColor = ink
        h.lineWidth = max(1.3, size * 0.09)
        h.lineJoin = .round
        let shine = CAShapeLayer()
        shine.path = CGPath(ellipseIn: CGRect(x: -0.30 * size, y: 0.02 * size, width: 0.16 * size, height: 0.11 * size), transform: nil)
        shine.fillColor = CGColor(gray: 1, alpha: 0.85)
        shine.setAffineTransform(CGAffineTransform(rotationAngle: 0.5))
        h.addSublayer(shine)
        return h
    }

    private func buildBadges() {
        // Hearts floating above him and a bit to the right: a big one and a small one.
        let k = min(scale, 1.4)
        thought.bounds = CGRect(x: 0, y: 0, width: 56 * k, height: 46 * k)
        thought.anchorPoint = CGPoint(x: 0, y: 0)
        let parts: [(CALayer, CGPoint)] = [
            (Self.heartLayer(22 * k), CGPoint(x: 27 * k, y: 22 * k)),
            (Self.heartLayer(13 * k), CGPoint(x: 46 * k, y: 36 * k)),
        ]
        for (layer, point) in parts {
            layer.position = point
            thought.addSublayer(layer)
        }
        thought.isHidden = true
        layer?.addSublayer(thought)

        // The polaroid hangs from his mouth: it lives inside the body so it moves with him,
        // and a copy of his muzzle is drawn over its top edge, so he's biting it.
        let w: CGFloat = 30 * k, h: CGFloat = 36 * k, m: CGFloat = 2.5 * k
        polaroid.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        polaroid.anchorPoint = CGPoint(x: 0.82, y: 0.94)     // the corner in his mouth
        polaroid.backgroundColor = CGColor(gray: 1, alpha: 1)
        polaroid.cornerRadius = 1.5
        polaroid.borderColor = CGColor(gray: 0, alpha: 0.12)
        polaroid.borderWidth = 0.5
        polaroid.shadowColor = CGColor(gray: 0, alpha: 1)
        polaroid.shadowOpacity = 0.22
        polaroid.shadowRadius = 2.5
        polaroid.shadowOffset = CGSize(width: 0, height: -1.5)
        polaroidPhoto.frame = CGRect(x: m, y: h - m - (w - 2 * m) - 3 * k, width: w - 2 * m, height: w - 2 * m)
        polaroidPhoto.contentsGravity = .resizeAspectFill
        polaroidPhoto.masksToBounds = true
        polaroidPhoto.backgroundColor = CGColor(gray: 0.9, alpha: 1)
        polaroid.addSublayer(polaroidPhoto)
        polaroid.isHidden = true
        body.addSublayer(polaroid)

        for l in [muzzle, muzzleFill, muzzleFillMask, muzzleLine] { l.frame = CGRect(origin: .zero, size: size) }
        muzzleFillMask.contentsGravity = .resizeAspect
        muzzleLine.contentsGravity = .resizeAspect
        muzzleFill.mask = muzzleFillMask
        muzzle.addSublayer(muzzleFill)
        muzzle.addSublayer(muzzleLine)
        let mouth = CAShapeLayer()
        mouth.path = Self.lipsPath(in: size)
        muzzle.mask = mouth
        muzzle.isHidden = true
        body.addSublayer(muzzle)
    }

    /// Where his mouth is, as a fraction of the drawing (from the bottom-left).
    private static let mouth = CGPoint(x: 0.225, y: 0.40)

    /// The muzzle above his smile, whose bottom edge runs exactly along the "w" of his lips
    /// (measured on the 720×376 drawing, y down). Drawn over the photo, it makes the corner
    /// disappear between his lips instead of behind a plain cut.
    private static func lipsPath(in size: CGSize) -> CGPath {
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / 720 * size.width, y: (376 - y) / 376 * size.height)
        }
        let p = CGMutablePath()
        p.move(to: pt(120, 222))
        p.addLine(to: pt(120, 200))                       // up beside the nose
        p.addLine(to: pt(202, 200))
        p.addLine(to: pt(202, 224))
        p.addLine(to: pt(195, 229))                       // right corner of the smile
        // Right lobe of the "w", along the underside of the lip line.
        p.addCurve(to: pt(172, 247), control1: pt(194, 238), control2: pt(184, 247))
        p.addCurve(to: pt(160, 238), control1: pt(165, 247), control2: pt(161, 243))   // centre notch
        p.addCurve(to: pt(146, 247), control1: pt(158, 243), control2: pt(153, 247))
        // Left lobe back up to the left corner.
        p.addCurve(to: pt(125, 229), control1: pt(134, 247), control2: pt(126, 238))
        p.closeSubpath()
        return p
    }

    /// Hearts floating above him: there's a message waiting. Click to open the chat.
    func showHeart(_ on: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thought.position = CGPoint(x: body.frame.minX + size.width * 0.27, y: body.frame.maxY - size.height * 0.40)
        thought.isHidden = !on
        CATransaction.commit()
        thought.removeAllAnimations()
        thought.sublayers?.forEach { $0.removeAllAnimations() }
        guard on else { return }
        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0; appear.toValue = 1; appear.duration = 0.3
        thought.add(appear, forKey: "appear")
        guard let parts = thought.sublayers else { return }
        for (i, part) in parts.enumerated() {
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.1; pop.toValue = 1
            pop.damping = 8
            pop.beginTime = CACurrentMediaTime() + Double(i) * 0.12
            pop.duration = pop.settlingDuration
            pop.fillMode = .backwards
            part.add(pop, forKey: "pop")
            guard !reduceMotion else { continue }
            // The hearts beat and bob, each at its own pace.
            let beat = CAKeyframeAnimation(keyPath: "transform.scale")
            beat.values = [1, 1.16, 1, 1.08, 1]
            beat.keyTimes = [0, 0.15, 0.3, 0.45, 1]
            beat.duration = i == 0 ? 1.3 : 1.05
            beat.repeatCount = .infinity
            beat.beginTime = CACurrentMediaTime() + 0.6 + Double(i) * 0.35
            part.add(beat, forKey: "beat")
            let bob = CABasicAnimation(keyPath: "position.y")
            bob.fromValue = part.position.y - 1.5; bob.toValue = part.position.y + 2
            bob.duration = i == 0 ? 1.9 : 1.5
            bob.autoreverses = true; bob.repeatCount = .infinity
            bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            part.add(bob, forKey: "bob")
        }
    }

    /// A few little hearts float up from his head (a "thinking of you").
    func burstHearts() {
        guard !reduceMotion else { return }
        let origin = CGPoint(x: body.frame.minX + size.width * 0.32, y: body.frame.maxY - size.height * 0.2)
        let sizes: [CGFloat] = [15, 10, 13, 8, 11]
        for (i, d) in sizes.enumerated() {
            let h = Self.heartLayer(d)
            h.position = origin
            h.opacity = 0
            layer?.addSublayer(h)
            let rise = CABasicAnimation(keyPath: "position")
            rise.fromValue = NSValue(point: origin)
            rise.toValue = NSValue(point: CGPoint(x: origin.x + CGFloat.random(in: -10...40), y: origin.y + CGFloat.random(in: 36...60)))
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]; fade.keyTimes = [0, 0.15, 0.65, 1]
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.4; grow.toValue = 1.1
            let g = CAAnimationGroup()
            g.animations = [rise, fade, grow]
            g.duration = 1.8
            g.beginTime = CACurrentMediaTime() + Double(i) * 0.16
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            g.fillMode = .backwards
            h.add(g, forKey: "float")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2 + Double(i) * 0.16) { h.removeFromSuperlayer() }
        }
    }

    /// He holds the photo she was sent in his mouth, like a dog carries a toy. nil puts it down.
    func showPolaroid(_ photo: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        polaroid.position = CGPoint(x: 172 / 720 * size.width, y: (376 - 236) / 376 * size.height)
        polaroidPhoto.contents = photo
        polaroid.isHidden = photo == nil
        muzzle.isHidden = photo == nil
        polaroid.transform = CATransform3DMakeRotation(0.32, 0, 0, 1)
        CATransaction.commit()
        polaroid.removeAllAnimations()
        guard photo != nil else { return }
        let drop = CASpringAnimation(keyPath: "transform.scale")
        drop.fromValue = 0.3; drop.toValue = 1
        drop.damping = 10; drop.duration = drop.settlingDuration
        polaroid.add(drop, forKey: "drop")
        guard !reduceMotion else { return }
        let swing = CABasicAnimation(keyPath: "transform.rotation.z")
        swing.fromValue = 0.26; swing.toValue = 0.38
        swing.duration = 1.5; swing.autoreverses = true; swing.repeatCount = .infinity
        swing.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        polaroid.add(swing, forKey: "swing")
    }

    // MARK: Bubble

    private func buildBubble() {
        Self.makeGlass(bubbleGlass, host: bubbleHost, content: bubble, radius: 11)
        bubbleText.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        bubbleText.fontSize = 12
        bubbleText.alignmentMode = .center
        bubbleText.isWrapped = true
        bubble.addSublayer(bubbleText)
        bubbleGlass.layer?.opacity = 0
        addSubview(bubbleGlass)
    }

    /// Long lines wrap onto a second line, and the bubble always stays inside the window.
    func say(_ text: String, seconds: TimeInterval = 2.5) {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let maxWidth = bounds.width - 8
        let one = (text as NSString).size(withAttributes: [.font: font]).width + 18
        let width = one <= maxWidth ? one : min(maxWidth, one / 2 + 30)   // two balanced lines
        let textHeight = ceil((text as NSString).boundingRect(
            with: CGSize(width: width - 18, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height)
        let height = textHeight + 8
        let centerX = body.frame.minX + size.width * 0.28
        let x = min(max(centerX - width / 2, 4), bounds.width - width - 4)
        let y = min(body.frame.maxY - size.height * 0.08, bounds.height - height - 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bubbleGlass.frame = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        bubbleHost.frame = bubbleGlass.bounds
        bubble.frame = bubbleHost.bounds
        bubbleText.string = text
        bubbleText.frame = CGRect(x: 9, y: 4, width: width - 18, height: textHeight)
        CATransaction.commit()
        guard let glassLayer = bubbleGlass.layer else { return }
        glassLayer.removeAllAnimations()
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.08, 0.85, 1]
        fade.duration = seconds
        glassLayer.add(fade, forKey: "say")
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
        case .dapple: CGColor(srgbRed: 0.80, green: 0.73, blue: 0.66, alpha: 1)
        }
    }

    /// A dapple coat: a light silvery-tan base with irregular chocolate patches of all sizes
    /// and a few lighter flecks, softly blurred. Seeded, so he always has the same spots.
    /// Drawn at the sprites' size (720×376) so it lines up with the fill mask.
    static let dapplePattern: CGImage? = {
        let w = 720, h = 376
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 0.80, green: 0.72, blue: 0.65, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var seed: UInt64 = 0xBA55_0770
        func rnd() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) % 10_000) / 10_000
        }
        // Irregular patches: clusters of overlapping ellipses.
        func patch(_ color: CGColor, count: Int, radius: ClosedRange<CGFloat>) {
            ctx.setFillColor(color)
            for _ in 0..<count {
                let cx = rnd() * CGFloat(w), cy = rnd() * CGFloat(h)
                let r = radius.lowerBound + rnd() * (radius.upperBound - radius.lowerBound)
                for _ in 0..<Int(2 + rnd() * 4) {
                    let rx = r * (0.5 + rnd() * 0.7), ry = r * (0.4 + rnd() * 0.6)
                    let ox = (rnd() - 0.5) * r * 1.3, oy = (rnd() - 0.5) * r * 1.0
                    ctx.fillEllipse(in: CGRect(x: cx + ox - rx, y: cy + oy - ry, width: rx * 2, height: ry * 2))
                }
            }
        }
        patch(CGColor(srgbRed: 0.46, green: 0.35, blue: 0.28, alpha: 0.8), count: 24, radius: 4...10)   // spots
        patch(CGColor(srgbRed: 0.42, green: 0.32, blue: 0.26, alpha: 0.75), count: 14, radius: 1.5...3.5) // freckles
        guard let sharp = ctx.makeImage() else { return nil }
        // Soften the edges a little, like fur.
        let input = CIImage(cgImage: sharp)
        let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: 1.4).cropped(to: input.extent)
        return CIContext().createCGImage(blurred, from: input.extent) ?? sharp
    }()

    /// The pattern as an image for SwiftUI swatches.
    static var dappleImage: NSImage? {
        dapplePattern.map { NSImage(cgImage: $0, size: CGSize(width: $0.width, height: $0.height)) }
    }
}
