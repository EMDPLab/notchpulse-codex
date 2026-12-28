import CoreGraphics
import Foundation
import SidePulseCore

public enum Signal: String, CaseIterable {
    case idle = "Idle"
    case working = "Working"
    case done = "Done"
    case waiting = "Waiting for input"
    case error = "Blocked or failed"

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
        outline.closeSubpath()
        path = outline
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
