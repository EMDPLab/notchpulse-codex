import CoreGraphics
import SidePulseCore

public enum SessionGroup: String {
    case all = "All"
    case local = "Local"
    case remote = "Remote"

    public func includes(_ status: AgentStatus) -> Bool {
        let remote = status.provider == "codex-remote"
        switch self {
        case .all: return true
        case .local: return !remote
        case .remote: return remote
        }
    }
}

public struct Dot {
    public var sessions: [AgentStatus] = []
    public var signal: Signal { sessions.first.map { Signal(mode: $0.mode) } ?? .idle }
    public var label: String {
        guard let first = sessions.first else { return "Idle" }
        if sessions.count > 1 { return "\(sessions.count) sessions · \(signal.rawValue)" }
        let name = SessionRows.menuProviderLabel(first.provider)
        let project = first.sessionLabel.map { " · " + SessionRows.shortened($0, limit: 24) } ?? ""
        return name + project + " · " + signal.rawValue
    }
}

public struct DotBoard {
    public static let choices = [0, 1, 2, 3, 4, 6]
    public private(set) var dots: [Dot] = []
    public init() {}

    private struct Key: Hashable {
        let provider: String
        let id: String
        init(_ status: AgentStatus) {
            provider = status.provider
            id = status.sessionID.flatMap { $0.isEmpty ? nil : $0 } ?? status.agentID
        }
    }

    public var mode: AgentMode {
        dots.compactMap { $0.sessions.first?.mode }.min { $0.priority < $1.priority } ?? .idleReady
    }

    public mutating func update(_ snapshot: MonitorSnapshot, requested: Int, pixels: Int,
                                group: SessionGroup = .all) {
        let sessions = SessionRows.recent(snapshot: snapshot, retention: 1200, limit: .max)
            .filter { group.includes($0) && !$0.acknowledged && $0.mode != .idleReady }
        let maxCount = pixels == 20 ? 4 : 6
        let automatic = sessions.count > 3 ? maxCount : 3
        let count = requested > 0 && Self.choices.contains(requested) ? min(requested, maxCount) : automatic
        let old = dots
        dots = Array(repeating: Dot(), count: count)
        // Keep a session in the same spot as its tools start and finish, even if its priority changes.
        let pinned = Dictionary(old.prefix(count).enumerated().compactMap { index, dot in
            dot.sessions.first.map { (Key($0), index) }
        }, uniquingKeysWith: min)
        let overflow = sessions.count > count
        let individual = overflow ? count - 1 : count
        let busy = sessions.filter { $0.mode.isActive }
        let complete = sessions.filter { !$0.mode.isActive }
        func previouslyShown(_ status: AgentStatus) -> Bool {
            (pinned[Key(status)] ?? individual) < individual
        }
        // Reserve existing positions first, giving live sessions precedence when space runs out.
        let selected = [busy, complete].flatMap { group in
            group.filter(previouslyShown) + group.filter { !previouslyShown($0) }
        }.prefix(individual)
        for status in selected where previouslyShown(status) {
            if let index = pinned[Key(status)] { dots[index].sessions = [status] }
        }
        var additions = selected.filter { !previouslyShown($0) }.makeIterator()
        for i in 0..<individual where dots[i].sessions.isEmpty {
            if let status = additions.next() { dots[i].sessions = [status] }
        }
        if overflow {
            let used = Set(selected.map(Key.init))
            dots[count - 1].sessions = sessions.filter { !used.contains(Key($0)) }
        }
    }
}

public enum DotDirection: String, CaseIterable {
    case vertical = "Vertical"
    case horizontal = "Horizontal"
}

/// The stored pixel preference controls thickness. Bar length adapts to the available space.
public struct BarLayout: Equatable {
    public let count: Int
    public let columns: Int
    public let rows: Int
    public let direction: DotDirection
    private let width: Int
    private let height: Int
    private let padding: Int
    private let scale: CGFloat
    private static let gap = 4
    var spacing: CGFloat { CGFloat(Self.gap) / scale }

    public init(count: Int, pixels: Int, direction: DotDirection = .vertical,
                heightPixels: Int = 64, scale: CGFloat = 2, standardBar: Bool = false) {
        self.count = max(1, count)
        self.direction = direction
        self.scale = scale
        let gap = Self.gap
        let thickness = min(pixels, max(1, heightPixels - 2))
        padding = min(4, max(0, (heightPixels - thickness) / 2))
        let available = heightPixels - 2 * padding
        let minimumHeight = direction == .vertical ? thickness : thickness + gap
        let capacity = max(1, (available + gap) / (minimumHeight + gap))
        let required = (self.count + capacity - 1) / capacity
        switch direction {
        case .vertical:
            columns = required
        case .horizontal:
            let preferred = min(self.count, pixels == 20 || count == 4 ? 2 : 3)
            columns = standardBar ? self.count : max(preferred, required)
        }
        rows = (self.count + columns - 1) / columns
        let length = max(thickness + gap, Int(16 * scale))
        if direction == .vertical {
            // Split the default 32-pixel stack into two 14-pixel bars and a 4-pixel gap.
            width = columns == 1 ? length : thickness + gap
            height = thickness
        } else {
            height = min(length, (available + gap) / rows - gap)
            width = min(thickness, max(1, height - gap))
        }
    }

    private var contentWidth: Int { (width + Self.gap) * columns - Self.gap }
    private var contentHeight: Int { (height + Self.gap) * rows - Self.gap }

    public var size: CGSize {
        CGSize(width: max(Placement.minimumWidth, CGFloat(contentWidth + 2 * padding) / scale),
               height: max(22, CGFloat(contentHeight + 2 * padding) / scale))
    }

    public func geometry(in bounds: CGRect) -> (background: CGRect, bars: [CGRect]) {
        let left = (bounds.midX * scale - CGFloat(contentWidth) / 2).rounded()
        let top = (bounds.midY * scale + CGFloat(contentHeight) / 2).rounded()
        let background = CGRect(x: (left - CGFloat(padding)) / scale,
                                y: (top - CGFloat(contentHeight + padding)) / scale,
                                width: CGFloat(contentWidth + 2 * padding) / scale,
                                height: CGFloat(contentHeight + 2 * padding) / scale)
        let bars = (0..<count).map { i in
            let column = direction == .vertical ? i / rows : i % columns
            let row = direction == .vertical ? i % rows : i / columns
            let x = left + CGFloat(column * (width + Self.gap))
            let y = top - CGFloat(row * (height + Self.gap) + height)
            return CGRect(x: x / scale, y: y / scale, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        }
        return (background, bars)
    }
}

extension AgentStatus {
    public var sessionLabel: String? {
        if let title = desktopThread?.title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " "),
           !title.isEmpty { return title }
        if provider == "codex-remote" {
            return displayName.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        return SessionRows.projectName(cwd: cwd)
    }
}
