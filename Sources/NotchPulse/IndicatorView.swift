import AppKit
import PulseMonitor

extension Signal {
    var color: NSColor {
        let rgb = sRGB
        return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }

    var symbol: String {
        switch self {
        case .idle: return "minus"
        case .working: return "rectangle.fill"
        case .done: return "checkmark.circle.fill"
        case .waiting: return "questionmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    var icon: NSImage? {
        let colors: [NSColor]
        switch self {
        case .idle, .working: colors = [color]
        case .done: colors = [.black, color]
        case .waiting, .error: colors = [.white, color]
        }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: rawValue)?
            .withSymbolConfiguration(.init(paletteColors: colors))
    }
}

final class IndicatorView: NSView {
    private let highlight = CALayer()
    private let backdrop = CALayer()
    private var lamps: [CALayer] = []
    // Separate layers keep the soft reflected light behind all bars. Only opacity
    // animates here, with no per-frame blur, screen capture or view redraw.
    private var glows: [CAGradientLayer] = []
    private var grid = BarLayout(count: 1, pixels: 10)
    private var rendered: [Signal] = []
    private var animating = false
    var notch: NotchLayout? {
        didSet {
            backdrop.isHidden = notch != nil
            needsLayout = true
        }
    }
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        highlight.backgroundColor = NSColor.white.withAlphaComponent(0.17).cgColor
        highlight.isHidden = true
        layer?.addSublayer(highlight)
        backdrop.backgroundColor = NSColor(srgbRed: 0.075, green: 0.08, blue: 0.095, alpha: 1).cgColor
        backdrop.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        backdrop.cornerCurve = .continuous
        layer?.addSublayer(backdrop)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let geometry = grid.geometry(in: bounds)
        let bars = notch?.bars ?? geometry.bars
        let allCorners: CACornerMask = [.layerMinXMinYCorner, .layerMinXMaxYCorner,
                                        .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        let outerCorners: CACornerMask = notch?.side == .right
            ? [.layerMaxXMinYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        if notch != nil {
            let content = bars.reduce(CGRect.null) { $0.union($1) }
            highlight.frame = content.insetBy(dx: -1.5, dy: -1.5).intersection(bounds)
            highlight.maskedCorners = outerCorners
            highlight.cornerRadius = 5
        } else {
            highlight.frame = bounds.insetBy(dx: 0.5, dy: 1)
            highlight.maskedCorners = allCorners
            highlight.cornerRadius = 6
        }
        backdrop.contentsScale = scale
        backdrop.frame = geometry.background
        backdrop.borderWidth = 1 / scale
        backdrop.cornerRadius = min(4, geometry.background.height / 4)
        for (glow, rect) in zip(glows, bars) {
            let radius = min(16, 10 + min(rect.width, rect.height) * 0.75)
            let center: CGFloat
            switch notch?.side {
            case .left: center = rect.minX + min(3, rect.width / 2)
            case .right: center = rect.maxX - min(3, rect.width / 2)
            default: center = rect.midX
            }
            glow.contentsScale = scale
            glow.frame = CGRect(x: center - radius, y: rect.midY - radius,
                                width: radius * 2, height: radius * 2)
        }
        for ((lamp, slot), signal) in zip(zip(lamps, bars), rendered) {
            let rect = signal.barFrame(in: slot, scale: scale)
            lamp.contentsScale = scale
            lamp.frame = rect
            let joined = rect.minX == bounds.minX || rect.maxX == bounds.maxX
            lamp.maskedCorners = joined ? outerCorners : allCorners
            lamp.cornerRadius = notch == nil ? min(1, 2 / scale) : min(rect.width, rect.height) / 2
        }
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() { needsLayout = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) {
        highlight.isHidden = false
        onHover?(true)
    }
    override func mouseExited(with event: NSEvent) {
        highlight.isHidden = true
        onHover?(false)
    }

    // A slow first menu build can otherwise consume the release as a dismissal.
    override func mouseDown(with event: NSEvent) {
        onHover?(false)
        highlight.isHidden = false
    }
    override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }
    override func mouseUp(with event: NSEvent) {
        // AppKit routes the release to the original view. Allow a small slip at the edges.
        guard bounds.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) else {
            highlight.isHidden = true
            return
        }
        onClick?()
        // A menu can consume the exit event while it tracks the pointer.
        if let window {
            highlight.isHidden = !bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
    }
    override func rightMouseUp(with event: NSEvent) { mouseUp(with: event) }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    func show(_ signals: [Signal], grid: BarLayout, animate: Bool, detail: String) {
        if self.grid != grid {
            self.grid = grid
            needsLayout = true
        }
        if accessibilityLabel() != detail { setAccessibilityLabel(detail) }
        guard signals != rendered || animate != animating else { return }
        if signals != rendered { needsLayout = true }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while lamps.count > signals.count {
            lamps.removeLast().removeFromSuperlayer()
            glows.removeLast().removeFromSuperlayer()
        }
        while lamps.count < signals.count {
            let glow = CAGradientLayer()
            glow.type = .radial
            glow.startPoint = CGPoint(x: 0.5, y: 0.5)
            glow.endPoint = CGPoint(x: 1, y: 1)
            glow.locations = [0, 0.29, 0.65, 1]
            layer?.insertSublayer(glow, above: backdrop)
            glows.append(glow)
            let lamp = CALayer()
            layer?.addSublayer(lamp)
            lamps.append(lamp)
            needsLayout = true
        }
        for (index, signal) in signals.enumerated() {
            if rendered.indices.contains(index), signal == rendered[index],
               animating == animate, rendered.count == signals.count { continue }
            let lamp = lamps[index]
            paint(lamp, glow: glows[index], signal: signal, animate: animate)
        }
        rendered = signals
        animating = animate
    }

    private func paint(_ lamp: CALayer, glow: CAGradientLayer, signal: Signal, animate: Bool) {
        lamp.removeAllAnimations()
        glow.removeAllAnimations()
        glow.opacity = 0
        glow.isHidden = true
        lamp.backgroundColor = signal.color.cgColor
        guard animate else { return }
        let cycle: CAKeyframeAnimation
        let pulse = CAKeyframeAnimation(keyPath: "opacity")
        switch signal {
        case .working:
            cycle = CAKeyframeAnimation(keyPath: "backgroundColor")
            let ember = NSColor(srgbRed: 1, green: 0.53, blue: 0.02, alpha: 1).cgColor
            let amber = NSColor(srgbRed: 1, green: 0.80, blue: 0.17, alpha: 1).cgColor
            cycle.values = [amber, ember, amber]
            cycle.keyTimes = [0, 0.5, 1]
            cycle.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 2)
            cycle.duration = 1.75
            pulse.values = [0.85, 0.09, 0.85]
        case .error:
            cycle = CAKeyframeAnimation(keyPath: "opacity")
            cycle.values = [1, 1, 0.2, 1, 1, 0.2, 1, 1]
            cycle.keyTimes = [0, 0.06, 0.12, 0.18, 0.25, 0.31, 0.37, 1]
            cycle.duration = 1.8
            pulse.values = [0.57, 0.57, 0, 0.84, 0.84, 0, 0.74, 0.57]
        default: return
        }
        glow.isHidden = false
        glow.colors = [1.0, 0.76, 0.22, 0.0].map { signal.color.withAlphaComponent($0).cgColor }
        pulse.keyTimes = cycle.keyTimes
        pulse.timingFunctions = cycle.timingFunctions
        pulse.duration = cycle.duration
        for animation in [cycle, pulse] {
            animation.repeatCount = .infinity
            // Slow ambient changes need fewer frames than the short double blink.
            animation.preferredFrameRateRange = signal == .working
                ? CAFrameRateRange(minimum: 6, maximum: 12, preferred: 10)
                : CAFrameRateRange(minimum: 10, maximum: 20, preferred: 16)
        }
        lamp.add(cycle, forKey: "activity")
        glow.add(pulse, forKey: "reflection")
    }
}

final class Indicator {
    struct Content {
        let signals: [Signal]
        let detail: String
    }

    private var panels: [SessionGroup: NSPanel] = [:]
    private var views: [SessionGroup: IndicatorView] = [:]
    private var backingPanel: NSPanel?
    private var backingOutline: NotchOutline?
    private var halo: CALayer?
    private var completion: CALayer?
    private var item: NSStatusItem?
    private var placement = Placement.split
    private var grids: [SessionGroup: BarLayout] = [:]
    var onClick: ((SessionGroup) -> Void)?
    let hover = HoverPreview()

    private func makePanel(_ frame: NSRect, on screen: NSScreen) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false, screen: screen)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovable = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.setFrame(frame, display: false)
        return p
    }

    private func updateBacking(on screen: NSScreen) {
        let outlines = placement.groups.compactMap { views[$0]?.notch?.outline }
        guard let outline = NotchOutline(combining: outlines),
              backingOutline?.frame != outline.frame || halo?.contentsScale != screen.backingScaleFactor else { return }
        // The extra area below the menu bar is entirely click-through.
        let frame = outline.haloFrame
        let backing = backingPanel ?? makePanel(frame, on: screen)
        backing.ignoresMouseEvents = true
        backing.backgroundColor = .clear
        backing.setFrame(frame, display: false)
        let shape = CAShapeLayer()
        shape.contentsScale = screen.backingScaleFactor
        var offset = CGAffineTransform(translationX: outline.frame.minX - frame.minX,
                                       y: outline.frame.minY - frame.minY)
        shape.path = outline.path.copy(using: &offset)
        shape.fillColor = NSColor.black.cgColor
        let surface = NSView(frame: NSRect(origin: .zero, size: frame.size))
        let light = CALayer()
        light.frame = surface.bounds
        light.contentsScale = screen.backingScaleFactor
        light.isHidden = true
        shape.addSublayer(light)
        let flash = CALayer()
        flash.frame = surface.bounds
        flash.contentsScale = screen.backingScaleFactor
        flash.opacity = 0
        shape.addSublayer(flash)
        completion = flash
        backingOutline = outline
        halo = light
        surface.layer = shape
        surface.wantsLayer = true
        backing.contentView = surface
        backing.orderFrontRegardless()
        backingPanel = backing
        for panel in panels.values { panel.orderFrontRegardless() }
    }

    private func showRedAlert(_ visible: Bool, animate: Bool) {
        guard let halo, let backingOutline else { return }
        let pulse = visible && animate
        guard halo.isHidden == visible || (halo.animation(forKey: "breathe") != nil) != pulse else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        halo.removeAnimation(forKey: "breathe")
        halo.isHidden = !visible
        guard visible else { return }
        if halo.contents == nil {
            halo.contents = backingOutline.redHalo(scale: halo.contentsScale)
        }
        halo.opacity = 0.9
        guard pulse else { return }
        // Keep a visible rim even in the dim phase. Only the error bar double-blinks.
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 1.0
        breathe.toValue = 0.48
        breathe.duration = 1.15
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        breathe.preferredFrameRateRange = CAFrameRateRange(minimum: 6, maximum: 12, preferred: 10)
        halo.add(breathe, forKey: "breathe")
    }

    /// The model layer stays transparent. Core Animation drops the transient
    /// opacity animation automatically, leaving the bars and any red alert intact.
    func flashCompletion() {
        guard let completion, let backingOutline else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if completion.contents == nil {
            completion.contents = backingOutline.completionHalo(scale: completion.contentsScale)
        }
        let flash = CAKeyframeAnimation(keyPath: "opacity")
        flash.values = [0, 1, 0.86, 0]
        flash.keyTimes = [0, 0.16, 0.32, 1]
        flash.duration = 0.85
        flash.timingFunctions = [.init(name: .easeOut), .init(name: .easeInEaseOut), .init(name: .easeOut)]
        flash.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 24, preferred: 20)
        completion.add(flash, forKey: "finished")
    }

    func position(_ placement: Placement) {
        hover.hide()
        self.placement = placement
        backingPanel?.orderOut(nil)
        backingPanel = nil
        backingOutline = nil
        halo = nil
        completion = nil
        for panel in panels.values { panel.orderOut(nil) }
        for view in views.values { view.removeFromSuperview() }
        views.removeAll()
        panels.removeAll()
        grids.removeAll()
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil

        let groups = placement.groups
        let screen = NSScreen.screens.first { screen in
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
                  right.minX > left.maxX else { return false }
            return groups.allSatisfy { placement.side(for: $0).hitFrame(left: left, right: right) != nil }
        }
        if screen == nil {
            // A single status item keeps the two targets adjacent and in the same order.
            let item = NSStatusBar.system.statusItem(withLength: Placement.minimumWidth * CGFloat(groups.count))
            item.autosaveName = "NotchPulse"
            self.item = item
        }
        for group in groups {
            let view = IndicatorView(frame: .zero)
            views[group] = view
            view.onHover = { [weak self, weak view] entered in
                guard let self, let view else { return }
                if entered { self.hover.enter(group, view: view) }
                else { self.hover.hide(group) }
            }
            view.onClick = { [weak self] in
                self?.hover.hide()
                self?.onClick?(group)
            }
            if let screen, let frame = placement.side(for: group).hitFrame(
                left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea) {
                let panel = makePanel(frame, on: screen)
                panel.backgroundColor = NSColor.black.withAlphaComponent(0.02)
                panel.ignoresMouseEvents = false
                view.autoresizingMask = [.width, .height]
                panel.contentView = view
                view.frame = NSRect(origin: .zero, size: frame.size)
                panels[group] = panel
            } else if let button = item?.button {
                view.autoresizingMask = [.height]
                button.addSubview(view)
            }
        }
    }

    func show(_ content: [SessionGroup: Content], pixels: Int, direction: DotDirection, animate: Bool) {
        let screen = panels.values.first?.screen
        let scale = screen?.backingScaleFactor ?? item?.button?.window?.backingScaleFactor ?? 2
        let available = screen?.auxiliaryTopRightArea?.height ?? item?.button?.bounds.height ?? 0
        let height = available > 0 ? available : NSStatusBar.system.thickness
        let next = content.mapValues {
            BarLayout(count: $0.signals.count, pixels: pixels, direction: direction,
                      heightPixels: Int(height * scale), scale: scale, standardBar: item != nil)
        }
        if let screen, next != grids {
            for (group, grid) in next {
                guard let panel = panels[group],
                      let layout = NotchLayout(grid: grid, side: placement.side(for: group),
                                               left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea) else { continue }
                views[group]?.notch = layout
                if panel.frame != layout.panel { panel.setFrame(layout.panel, display: true) }
            }
            updateBacking(on: screen)
        } else if let item {
            let length = next.values.reduce(CGFloat.zero) { $0 + $1.size.width }
            if item.length != length { item.length = length }
            var x: CGFloat = 0
            for group in placement.groups {
                guard let grid = next[group] else { continue }
                let frame = CGRect(x: x, y: 0, width: grid.size.width, height: height)
                if views[group]?.frame != frame { views[group]?.frame = frame }
                x += grid.size.width
            }
        }
        grids = next
        let alert = content.values.contains { $0.signals.contains(where: \.isRedAlert) }
        if !animate || (alert && halo?.isHidden == true) { completion?.removeAnimation(forKey: "finished") }
        showRedAlert(alert, animate: animate)
        for (group, display) in content {
            guard let grid = grids[group] else { continue }
            views[group]?.show(display.signals, grid: grid, animate: animate, detail: display.detail)
        }
        hover.refresh()
    }

    func open(_ menu: NSMenu, for group: SessionGroup) {
        hover.hide()
        guard let view = views[group], let window = view.window else { return }
        let button = window.convertToScreen(view.convert(view.bounds, to: nil))
        let y = panels[group] != nil ? (window.screen?.auxiliaryTopRightArea?.minY ?? button.minY) : button.minY
        menu.popUp(positioning: nil, at: NSPoint(x: button.midX - menu.size.width / 2, y: y - 3), in: nil)
    }
}
