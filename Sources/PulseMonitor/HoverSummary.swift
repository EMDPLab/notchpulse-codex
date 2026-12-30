import Foundation
import SidePulseCore

/// Keep hover content independent of transcript text, command arguments and file paths.
public struct HoverSummary: Equatable {
    public struct Row: Equatable {
        public let slot: Int
        public let name: String
        public let provider: String
        public let signal: Signal
        public let reason: String

        fileprivate init(_ status: AgentStatus, slot: Int) {
            self.slot = slot
            provider = SessionRows.menuProviderLabel(status.provider)
            let label = status.sessionLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let identifier = String((status.sessionID ?? "").prefix(8))
            name = label.isEmpty ? (identifier.isEmpty ? provider : identifier) : label
            signal = Signal(mode: status.mode)
            reason = Self.reason(for: status)
        }

        private static func reason(for status: AgentStatus) -> String {
            let tool = status.toolName?.split(separator: ".").last
            switch Signal(mode: status.mode) {
            case .waiting:
                if status.eventName == "PermissionRequest" || tool == "ask_permission" {
                    switch tool {
                    case "exec_command", "Bash", "Shell": return "Approve command"
                    case "apply_patch", "Write", "Edit", "MultiEdit": return "Approve file changes"
                    default: return "Approval needed"
                    }
                }
                switch status.eventName {
                case "Question", "PreToolUse", "PostToolUse": return "Answer needed"
                case "Stop": return "Review plan"
                default: return "Waiting for input"
                }
            case .error: return "Blocked or failed"
            case .working: return status.mode == .toolRunning ? "Running a tool" : "Working"
            case .done: return "Finished"
            case .idle: return "Idle"
            }
        }
    }

    public let group: SessionGroup
    public let rows: [Row]
    public let count: Int

    public init(group: SessionGroup, board: DotBoard) {
        self.group = group
        let slots = board.dots.enumerated().flatMap { index, dot in
            dot.sessions.map { (index + 1, $0) }
        }
        count = slots.count
        // Preserve bar order except when a grouped slot would hide a request.
        let visible = slots.count <= 6 ? slots :
            slots.filter { Signal(mode: $0.1.mode).isRedAlert } +
            slots.filter { !Signal(mode: $0.1.mode).isRedAlert }
        rows = visible.prefix(6).map { Row($0.1, slot: $0.0) }
    }
}
