import CoreGraphics
import Foundation
import SidePulseCore

public enum Signal: String, CaseIterable {
    case idle = "Idle"
    case working = "Working"
    case done = "Done"
    case waiting = "Waiting for input"
    case error = "Blocked or failed"

    public var isRedAlert: Bool { self == .waiting || self == .error }

    public var sRGB: (red: CGFloat, green: CGFloat, blue: CGFloat) {
        switch self {
        case .idle: return (0.40, 0.40, 0.40)
        case .working: return (1, 0.69, 0.10)
        case .done: return (0.36, 1, 0.35)
        case .waiting, .error: return (1, 0.22, 0.25)
        }
    }

    /// Shrink only the paint inside a vacant slot, keeping its notch edge and hit area.
    public func barFrame(in slot: CGRect, scale: CGFloat) -> CGRect {
        guard self == .idle, scale > 0 else { return slot }
        let pixels = (slot.height * scale).rounded()
        let height = max(1, min((pixels * 0.4).rounded(), (2.5 * scale).rounded()))
        let inset = max(0, ((pixels - height) / 2).rounded(.down)) / scale
        return slot.insetBy(dx: 0, dy: inset)
    }

    public init(mode: AgentMode) {
        switch mode {
        case .idleReady, .unknown: self = .idle
        case .working, .toolRunning, .longTaskProgress: self = .working
        case .waitingForInput: self = .waiting
        case .blockedError: self = .error
        case .completed: self = .done
        }
    }
}

/// Compare session identities, not bar positions. A completed row can move to
/// the stale list while another session is still active on either side.
public struct CompletionPulse {
    private var finished: Set<String>?
    private var active = Set<String>()

    public init() {}

    public mutating func consume(_ snapshot: MonitorSnapshot) -> Bool {
        var next = Set<String>()
        var running = Set<String>()
        var pulse = false
        let rows = SessionRows.recent(snapshot: snapshot, retention: SnapshotBuilder.completedVisible, limit: .max)
        for row in rows where !row.acknowledged {
            if row.mode.isActive { running.insert(row.agentID) }
            guard row.mode == .completed else { continue }
            next.insert(row.agentID)
            // Seed silently at launch and skip historical results on a rescan.
            if let finished, !finished.contains(row.agentID),
               active.contains(row.agentID) || row.age(now: snapshot.collectedAt) <= 15 {
                pulse = true
            }
        }
        finished = next
        active = running
        return pulse
    }
}

public enum Placement: String, CaseIterable {
    case split = "Local Left · Remote Right"
    case right = "Right of Notch"
    case left = "Left of Notch"
    case standard = "Standard Menu Bar"

    public static let minimumWidth: CGFloat = 22

    public var groups: [SessionGroup] { self == .split ? [.local, .remote] : [.all] }

    public func side(for group: SessionGroup) -> Placement {
        guard self == .split else { return self }
        return group == .local ? .left : .right
    }

    public func hitFrame(left: CGRect?, right: CGRect?, size: CGSize = .zero) -> CGRect? {
        guard self == .left || self == .right, let area = self == .right ? right : left,
              area.height > 0, area.height >= size.height else { return nil }
        // Anchor on a whole point outside the cutout and include the top screen edge.
        let width = max(Self.minimumWidth, size.width.rounded(.up))
        let x = self == .right ? area.minX.rounded(.up) : area.maxX.rounded(.down) - width
        let frame = CGRect(x: x, y: area.minY, width: width, height: area.height)
        return area.contains(frame) ? frame : nil
    }
}

/// A single continuous silhouette behind the camera and the attached button.
/// Only the button receives clicks. The small curves at the top meet the screen edge.
public struct NotchOutline {
    public let frame: CGRect
    public let path: CGPath
    private let rim: CGPath

    // Leave space for the feather below and beside the camera, never above the display.
    private static let spread: CGFloat = 16
    public var haloFrame: CGRect {
        CGRect(x: frame.minX - Self.spread, y: frame.minY - Self.spread,
               width: frame.width + 2 * Self.spread, height: frame.height + Self.spread)
    }

    /// Rasterized once per outline, at the display's backing scale. Stroke the open edge
    /// so the camera stays dark and no horizontal stripe crosses the top of the screen.
    public func redHalo(scale: CGFloat) -> CGImage? {
        halo(scale: scale, completion: false)
    }

    public func completionHalo(scale: CGFloat) -> CGImage? {
        halo(scale: scale, completion: true)
    }

    private func halo(scale: CGFloat, completion: Bool) -> CGImage? {
        guard scale.isFinite, scale > 0, scale <= 8,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(ceil(haloFrame.width * scale)),
                                      height: Int(ceil(haloFrame.height * scale)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: Self.spread, y: Self.spread)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        // A broad spill and narrow bright core. The bars sit above both layers.
        let green = Signal.done.sRGB
        for radius in stride(from: Self.spread, through: 1, by: -0.5) {
            let falloff = 1 - radius / Self.spread
            context.setStrokeColor(red: completion ? 0.06 : 1, green: completion ? 1 : 0.025,
                                   blue: completion ? 0.20 : 0.09, alpha: 0.20 * falloff * falloff)
            context.setLineWidth(2 * radius)
            context.addPath(rim)
            context.strokePath()
        }
        context.setStrokeColor(red: completion ? green.red : 1, green: completion ? green.green : 0.15,
                               blue: completion ? green.blue : 0.20, alpha: 0.96)
        context.setLineWidth(3)
        context.addPath(rim)
        context.strokePath()
        context.setStrokeColor(red: completion ? 0.72 : 1, green: completion ? 1 : 0.56,
                               blue: completion ? 0.68 : 0.51, alpha: 0.82)
        context.setLineWidth(1)
        context.addPath(rim)
        context.strokePath()
        return context.makeImage()
    }

    public init?(left: CGRect?, right: CGRect?, button: CGRect) {
        guard let left, let right, left.maxX < right.minX,
              left.contains(button) || right.contains(button), button.height > 0 else { return nil }
        let shoulder = min(5, (button.height / 6).rounded(.down))
        let start = min(left.maxX, button.minX).rounded(.down)
        let end = max(right.minX, button.maxX).rounded(.up)
        self.init(frame: CGRect(x: start - shoulder, y: button.minY,
                                width: end - start + 2 * shoulder, height: button.height))
    }

    /// Both buttons must sit in front of one continuous backdrop.
    public init?(combining outlines: [NotchOutline]) {
        guard let first = outlines.first else { return nil }
        if outlines.count == 1 { self = first; return }
        self.init(frame: outlines.reduce(CGRect.null) { $0.union($1.frame) })
    }

    private init(frame: CGRect) {
        self.frame = frame
        let shoulder = min(5, (frame.height / 6).rounded(.down))
        let radius = min(9, frame.height * 0.28)

        // Local AppKit coordinates, with y = 0 at the bottom of the menu bar.
        let l = shoulder, r = frame.width - shoulder, top = frame.height
        // Ease into the lower edge while keeping the outermost bar inside the curve.
        let inset = radius * 0.22
        let outline = CGMutablePath()
        outline.move(to: CGPoint(x: frame.width, y: top))
        outline.addArc(tangent1End: CGPoint(x: r, y: top), tangent2End: CGPoint(x: r, y: 0), radius: shoulder)
        outline.addLine(to: CGPoint(x: r, y: radius))
        outline.addCurve(to: CGPoint(x: r - radius, y: 0), control1: CGPoint(x: r, y: inset),
                         control2: CGPoint(x: r - inset, y: 0))
        outline.addLine(to: CGPoint(x: l + radius, y: 0))
        outline.addCurve(to: CGPoint(x: l, y: radius), control1: CGPoint(x: l + inset, y: 0),
                         control2: CGPoint(x: l, y: inset))
        outline.addArc(tangent1End: CGPoint(x: l, y: top), tangent2End: CGPoint(x: 0, y: top), radius: shoulder)
        rim = outline
        let closed = CGMutablePath()
        closed.addPath(outline)
        closed.closeSubpath()
        path = closed
    }
}

/// The drawing can contract independently of the full-height button. Paint a little
/// way under the camera to cover the rounded cutout and the safe-area margin.
public struct NotchLayout {
    public let side: Placement
    public let panel: CGRect
    public let outline: NotchOutline
    public let bars: [CGRect]

    public init?(grid: BarLayout, side: Placement, left: CGRect?, right: CGRect?) {
        guard let left, let right,
              let target = side.hitFrame(left: left, right: right, size: grid.size) else { return nil }
        let overlap = min(9, ((right.minX - left.maxX) / 2).rounded(.down))
        guard overlap > 0 else { return nil }
        self.side = side
        let onRight = side == .right
        let origin = onRight ? target.minX - overlap : target.minX
        let panel = CGRect(x: origin, y: target.minY, width: target.width + overlap, height: target.height)
        self.panel = panel

        let cells = grid.geometry(in: CGRect(origin: .zero, size: target.size)).bars
        let thickness = min(cells[0].height, cells[0].width)
        let gap = grid.spacing
        let span = CGFloat(grid.columns) * (thickness + gap) - gap
        let length = min(target.width, span + 3)
        let extensionFrame = CGRect(x: onRight ? target.minX : target.maxX - length,
                                    y: target.minY, width: length, height: target.height)
        guard let outline = NotchOutline(left: left, right: right, button: extensionFrame) else { return nil }
        self.outline = outline

        // Maintain reading order even when the display is attached on the left.
        let first = onRight ? overlap : target.width - span
        bars = cells.enumerated().map { index, cell in
            let column = grid.direction == .vertical ? index / grid.rows : index % grid.columns
            let x = first + CGFloat(column) * (thickness + gap)
            let start = onRight && column == 0 ? 0 : x
            let end = !onRight && column == grid.columns - 1 ? panel.width : x + thickness
            return CGRect(x: start, y: cell.minY, width: end - start, height: cell.height)
        }
    }
}
