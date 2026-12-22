import AppKit
import OutputWindowKit

/// Borderless, never key or main, on every Space.
final class OutputPanel: NSPanel {
    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 480, height: 270), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        collectionBehavior = [
            .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary, .canJoinAllApplications,
        ]
        hidesOnDeactivate = false
        canHide = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        isOpaque = true
        hasShadow = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Flat colour, a one-pixel border, and the strip that says how to get rid of the window. `capture`
/// puts a picture in between.
final class CurtainView: NSView {
    var seconds = 0 {
        didSet {
            guard seconds != oldValue else { return }
            needsDisplay = true
            strip?.needsDisplay = true
        }
    }
    private let onDoubleClick: () -> Void
    private var strip: StripView?

    init(onDoubleClick: @escaping () -> Void) {
        self.onDoubleClick = onDoubleClick
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    /// The panel is never key, so every click is a "first" one.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 { onDoubleClick() }
    }

    /// `picture` fills the window; the border and the strip move to a view above it.
    func show(picture: NSView) {
        wantsLayer = true
        let strip = StripView(curtain: self)
        for view in [picture, strip] {
            // Also now: `resizeSubviews` is not called if the window keeps the size it has.
            view.frame = bounds
            addSubview(view)
        }
        self.strip = strip
    }

    /// Every click is for this view, also one on the picture or the strip.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        for view in subviews { view.frame = bounds }
    }

    override func draw(_ dirtyRect: NSRect) {
        background.setFill()
        bounds.fill()
        drawBorderAndStrip()
    }

    fileprivate func drawBorderAndStrip() {
        NSColor.white.setFill()
        bounds.frame(withWidth: 1 / (window?.backingScaleFactor ?? 1))
        let text = "S4 test · closes in \(seconds) s · Control-Option-Command-Q, or double-click"
        let font = NSFont.monospacedDigitSystemFont(ofSize: bounds.width < 1000 ? 11 : 20, weight: .regular)
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let size = string.size()
        let origin = CGPoint(x: (bounds.width - size.width) / 2, y: 20)
        // Readable over a picture too.
        background.setFill()
        CGRect(origin: origin, size: size).insetBy(dx: -6, dy: -3).fill()
        string.draw(at: origin)
    }

    private var background: NSColor { NSColor(srgbRed: 0.08, green: 0.1, blue: 0.16, alpha: 1) }
}

/// Draws the curtain's border and strip over a picture, and nothing else.
private final class StripView: NSView {
    private unowned let curtain: CurtainView

    init(curtain: CurtainView) {
        self.curtain = curtain
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) { curtain.drawBorderAndStrip() }
}

/// The real window behind the session's protocol.
final class PanelWindow: OutputWindow {
    let panel = OutputPanel()
    private let view: CurtainView

    init(picture: NSView? = nil, onDoubleClick: @escaping () -> Void) {
        view = CurtainView(onDoubleClick: onDoubleClick)
        panel.contentView = view
        if let picture { view.show(picture: picture) }
    }

    var id: Int { panel.windowNumber }

    func setFrame(_ bounds: CGRect) {
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        panel.setFrame(appKitFrame(bounds, mainDisplayHeight: mainHeight), display: true)
    }

    func setLevel(_ level: Int) { panel.level = NSWindow.Level(rawValue: level) }

    func setAlpha(_ alpha: Double, over seconds: Double) {
        guard seconds > 0 else {
            panel.alphaValue = alpha
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            panel.animator().alphaValue = alpha
        }
    }

    func setCountdown(_ seconds: Int) { view.seconds = seconds }

    func orderFront(_ permit: ShowPermit) { panel.orderFrontRegardless() }

    func orderOut() { panel.orderOut(nil) }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }
}

/// The system's levels, in the order of the spec: status, pop-up, screen saver, shielding.
let namedLevels = [
    Int(CGWindowLevelForKey(.statusWindow)), Int(CGWindowLevelForKey(.popUpMenuWindow)), screenSaverLevel,
    Int(CGShieldingWindowLevel()),
]
/// Used by `safety` and `pin`, which have no level of their own.
let screenSaverLevel = Int(CGWindowLevelForKey(.screenSaverWindow))

/// Builds the panel as the other commands do, without a session, so it cannot be put on screen.
@MainActor
func selfCheck() -> Int32 {
    _ = NSApplication.shared
    let window = PanelWindow {}
    window.setLevel(screenSaverLevel)
    if let display = connectedDisplays()?.first { window.setFrame(display.bounds) }
    let panel = window.panel
    let expected: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary, .canJoinAllApplications,
    ]
    let pid = Int(getpid())
    let onScreen = windowList(.optionOnScreenOnly).count { $0.pid == pid }
    let crashesEnd = SystemExits.crashesEndAtOnce()
    let checks = [
        ("level \(panel.level.rawValue)", panel.level.rawValue == screenSaverLevel),
        ("collection behaviour \(panel.collectionBehavior.rawValue)", panel.collectionBehavior == expected),
        ("canBecomeKey \(panel.canBecomeKey)", !panel.canBecomeKey),
        ("canBecomeMain \(panel.canBecomeMain)", !panel.canBecomeMain),
        ("accepts mouse events \(!panel.ignoresMouseEvents)", !panel.ignoresMouseEvents),
        ("has a window id before it is shown \(window.id > 0)", window.id > 0),
        ("crashes and Control-\\ end the process at once \(crashesEnd)", crashesEnd),
        ("visible \(panel.isVisible)", !panel.isVisible),
        ("on-screen windows of this process: \(onScreen)", onScreen == 0),
    ]
    let names = zip(["status", "pop-up", "screen saver", "shielding"], namedLevels).map { "\($0) \($1)" }
    print("levels: \(names.joined(separator: ", ")); highest used \(limitedLevel(.max, named: namedLevels))")
    print("ladder for an engine at layer 0: \(ladder(engineLayer: 0, named: namedLevels))")
    for (text, passed) in checks { print("\(passed ? "ok  " : "FAIL") \(text)") }
    return checks.allSatisfy(\.1) ? 0 : 1
}
