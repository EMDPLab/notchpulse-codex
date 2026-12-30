import AppKit
import PulseMonitor

/// A click-through, nonactivating preview. Only a pointer hovering a bar gets a timer.
final class HoverPreview {
    var board: ((SessionGroup) -> DotBoard?)?
    private var pending: DispatchWorkItem?
    private var panel: NSPanel?
    private weak var anchor: NSView?
    private var group: SessionGroup?

    func enter(_ group: SessionGroup, view: NSView) {
        hide()
        guard board?(group) != nil else { return }
        self.group = group
        anchor = view
        let item = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.refresh()
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(110), execute: item)
    }

    func hide(_ leaving: SessionGroup? = nil) {
        guard leaving == nil || leaving == group else { return }
        pending?.cancel()
        pending = nil
        group = nil
        anchor = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func refresh() {
        guard let group, pending == nil else { return }
        guard let view = anchor, let window = view.window, let screen = window.screen,
              let current = board?(group) else { hide(); return }
        let button = window.convertToScreen(view.convert(view.bounds, to: nil))
        guard button.insetBy(dx: -0.5, dy: -0.5).contains(NSEvent.mouseLocation) else { hide(); return }
        let summary = HoverSummary(group: group, board: current)
        let card = (panel?.contentView as? PreviewCard) ?? PreviewCard(frame: .zero)
        if card.summary == summary { return }
        card.summary = summary
        let area = screen.frame.insetBy(dx: 8, dy: 0)
        let width = min(312, area.width)
        let x = max(area.minX, min(button.midX - width / 2, area.maxX - width))
        let frame = NSRect(x: x.rounded(), y: button.minY - 6 - card.height, width: width, height: card.height)
        if let panel {
            panel.setFrame(frame, display: true)
            return
        }
        let popup = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        popup.level = .init(rawValue: window.level.rawValue + 1)
        popup.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        popup.isReleasedWhenClosed = false
        popup.isOpaque = false
        popup.backgroundColor = .clear
        popup.hasShadow = true
        popup.ignoresMouseEvents = true
        popup.hidesOnDeactivate = false
        popup.animationBehavior = .none
        popup.contentView = card
        popup.setFrame(frame, display: true)
        popup.orderFrontRegardless()
        panel = popup
    }
}

private final class PreviewCard: NSView {
    override var isFlipped: Bool { true }
    var summary: HoverSummary? { didSet { needsDisplay = true } }
    var height: CGFloat {
        guard let summary else { return 0 }
        return 44 + CGFloat(max(1, summary.rows.count)) * 49
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let summary else { return }
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        NSColor(srgbRed: 0.075, green: 0.083, blue: 0.102, alpha: 0.99).setFill()
        card.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        card.lineWidth = 1
        card.stroke()
        let dim = NSColor(white: 0.72, alpha: 1)
        func text(_ value: String, _ rect: NSRect, _ font: NSFont, _ color: NSColor,
                  _ alignment: NSTextAlignment = .left) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = alignment
            (value as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color,
                                                                .paragraphStyle: style])
        }
        func rule(_ y: CGFloat) {
            NSColor.white.withAlphaComponent(0.11).setFill()
            NSRect(x: 14, y: y, width: bounds.width - 28, height: 0.5).fill()
        }
        let side = summary.group == .all ? "Sessions" : summary.group.rawValue
        let symbol = summary.group == .remote ? "network" : "laptopcomputer"
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [dim]))
        icon?.draw(in: NSRect(x: 14, y: 10, width: 16, height: 16))
        text(side, NSRect(x: 36, y: 10, width: 120, height: 18), .systemFont(ofSize: 12, weight: .semibold), .white)
        let count = summary.count > summary.rows.count ? "Showing \(summary.rows.count) of \(summary.count)" :
            "\(summary.count) session" + (summary.count == 1 ? "" : "s")
        text(count, NSRect(x: bounds.width - 143, y: 11, width: 128, height: 17),
             .systemFont(ofSize: 11, weight: .medium), dim, .right)
        rule(35)
        if summary.rows.isEmpty {
            text("No active sessions", NSRect(x: 14, y: 53, width: bounds.width - 28, height: 22),
                 .systemFont(ofSize: 13), dim, .center)
        }
        for (index, row) in summary.rows.enumerated() {
            let y = 38 + 49 * CGFloat(index)
            if index > 0 { rule(y) }
            let color = row.signal.color
            color.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: NSRect(x: 14, y: y + 12, width: 25, height: 25),
                         xRadius: 7, yRadius: 7).fill()
            text(String(row.slot), NSRect(x: 14, y: y + 16, width: 25, height: 19),
                 .monospacedDigitSystemFont(ofSize: 13, weight: .semibold), color, .center)
            text(row.name, NSRect(x: 49, y: y + 6, width: bounds.width - 63, height: 19),
                 .systemFont(ofSize: 13, weight: .semibold), .white)
            let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
            let reasonWidth = ceil((row.reason as NSString).size(withAttributes: [.font: font]).width) + 2
            text(row.reason, NSRect(x: 49, y: y + 26, width: reasonWidth, height: 17), font, color)
            text(" ·  " + row.provider, NSRect(x: 49 + reasonWidth, y: y + 26,
                                             width: bounds.width - 63 - reasonWidth, height: 17), font, dim)
        }
    }
}
