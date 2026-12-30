import Foundation
import SidePulseCore

enum Input: Equatable {
    case codex, claude, hook(String)
}

private typealias Object = [String: Any]

/// The transcript path is read-only. Only lifecycle metadata crosses into SidePulse.
struct SessionReader {
    let input: Input
    private var session: String
    private var cwd: String?
    private var ignored = false
    private var questions: [String: String] = [:]
    private var asyncQuestion = false

    init(input: Input, url: URL) {
        self.input = input
        let name = url.deletingPathExtension().lastPathComponent
        let suffix = String(name.suffix(36))
        session = UUID(uuidString: suffix) == nil ? name : suffix
    }

    mutating func read(_ data: Data) -> HookEvent? {
        if case .hook(let provider) = input {
            return EventParser.parseLine(provider: provider, line: String(decoding: data, as: UTF8.self))
        }
        guard !ignored, let row = try? JSONSerialization.jsonObject(with: data) as? Object,
              let type = row["type"] as? String else { return nil }
        if input == .codex, type == "session_meta", let p = row["payload"] as? Object {
            session = p["id"] as? String ?? session
            cwd = p["cwd"] as? String
            if let source = p["source"] as? Object {
                ignored = source["internal"] != nil || source["subagent"] != nil
            }
            ignored = ignored || (p["thread_source"] as? String == "internal")
            return nil
        }
        guard let stamp = row["timestamp"] as? String, let time = TimeFormat.parse(stamp) else { return nil }
        var name: String?
        var tool: String?
        var fields = JSONObject()
        if input == .codex, let p = row["payload"] as? Object {
            let kind = p["type"] as? String ?? ""
            if type == "turn_context" { cwd = p["cwd"] as? String ?? cwd }
            if type == "event_msg" {
                switch kind {
                case "task_started", "turn_started", "user_message": name = "UserPromptSubmit"
                case "task_complete", "turn_complete", "turn_completed": name = "Stop"
                case "turn_aborted", "task_aborted": name = "Interrupt"
                case "turn_failed", "task_failed": name = "StopFailure"
                case "exec_approval_request": name = "PermissionRequest"; tool = "exec_command"
                case "apply_patch_approval_request": name = "PermissionRequest"; tool = "apply_patch"
                case "request_user_input": name = "PreToolUse"; tool = "request_user_input"
                case "user_input_response": name = "PostToolUse"; tool = "request_user_input"
                default: break
                }
            } else if type == "response_item" {
                let callID = p["call_id"] as? String
                switch kind {
                case "function_call", "custom_tool_call", "local_shell_call":
                    name = "PreToolUse"
                    let base = (p["name"] as? String)?.split(separator: ".").last.map(String.init)
                    tool = base
                    if let callID, let base, ["request_user_input", "request_user_input_async"].contains(base) {
                        questions[callID] = base
                    }
                case "function_call_output", "custom_tool_call_output":
                    name = "PostToolUse"
                    if let callID { tool = questions.removeValue(forKey: callID) }
                    if tool == "request_user_input_async", let output = p["output"] as? String,
                       let reply = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? Object,
                       reply["accepted"] as? Bool == true {
                        fields["tool_response"] = .object(["accepted": .bool(true)])
                        asyncQuestion = true
                    }
                case "message":
                    if p["role"] as? String == "assistant",
                       ["final", "final_answer"].contains(p["phase"] as? String ?? "") { name = "Stop" }
                    if p["role"] as? String == "user", asyncQuestion { name = "UserPromptSubmit" }
                default: break
                }
            }
        } else if input == .claude {
            guard row["isSidechain"] as? Bool != true else { return nil }
            session = row["sessionId"] as? String ?? session
            cwd = row["cwd"] as? String ?? cwd
            let message = row["message"] as? Object
            let items = message?["content"] as? [Object] ?? []
            switch type {
            case "user":
                let results = items.filter { $0["type"] as? String == "tool_result" }
                if results.isEmpty {
                    if row["isMeta"] as? Bool != true { name = "UserPromptSubmit" }
                } else {
                    for result in results {
                        if let id = result["tool_use_id"] as? String,
                           let question = questions.removeValue(forKey: id) { tool = question }
                    }
                    name = results.contains { $0["is_error"] as? Bool == true } ? "PostToolUseFailure" : "PostToolUse"
                }
            case "assistant":
                if row["isApiErrorMessage"] as? Bool == true || row["error"] is String { name = "StopFailure" }
                else if let call = items.first(where: { $0["type"] as? String == "tool_use" }) {
                    name = "PreToolUse"
                    tool = call["name"] as? String
                    if tool == "AskUserQuestion", let id = call["id"] as? String { questions[id] = tool }
                } else if ["end_turn", "stop_sequence"].contains(message?["stop_reason"] as? String ?? "") {
                    name = "Stop"
                } else { name = "PreInvocation" }
            case "system":
                switch row["subtype"] as? String {
                case "turn_duration", "stop_hook_summary": name = "Stop"
                case "api_error": name = "StopFailure"
                default: break
                }
            default: break
            }
        }
        guard let name else { return nil }
        if ["UserPromptSubmit", "Stop", "StopFailure", "Interrupt"].contains(name) {
            questions.removeAll()
            asyncQuestion = false
        }
        return HookEvent(provider: input == .codex ? "codex" : "claude", loggedAt: time, eventName: name,
                         raw: fields, sessionID: session, cwd: cwd, toolName: tool)
    }
}

struct FileTail {
    private var tail = LineTail()
    private var reader: SessionReader
    private let input: Input
    let url: URL
    var touched: Date { tail.touched }
    static let limit = 2 * 1024 * 1024

    init(url: URL, input: Input) {
        self.url = url
        self.input = input
        self.reader = SessionReader(input: input, url: url)
    }

    mutating func updates(now: Date) -> [HookEvent] {
        var events: [HookEvent] = []
        var parser = reader
        let url = self.url, input = self.input
        tail.read(url: url, now: now, limit: Self.limit, header: input == .codex,
                  reset: { parser = SessionReader(input: input, url: url) }) { line in
            if let event = parser.read(line), now.timeIntervalSince(event.loggedAt) <= 3600 { events.append(event) }
        }
        reader = parser
        return events
    }
}

/// Keep partial bytes across writes and bound recovery after a long pause.
struct LineTail {
    private var offset: Int64 = 0
    private var inode: ino_t = 0
    private var partial = Data()
    private var skipping = false
    private var logHandle: FileHandle?
    private var boundary = Data()
    private(set) var touched = Date.distantPast

    mutating func read(url: URL, now: Date, limit: Int, header: Bool = false, followLog: Bool = false,
                       reset: () -> Void = {}, consume: (Data) -> Void) {
        var st = stat()
        let file: FileHandle
        if let logHandle, lstat(url.path, &st) == 0, st.st_ino == inode {
            file = logHandle
        } else {
            let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { logHandle = nil; return }
            file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard fstat(fd, &st) == 0 else { return }
        }
        guard st.st_mode & S_IFMT == S_IFREG,
              now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) < 3700 else { return }
        if st.st_ino != inode || st.st_size < offset {
            self = LineTail()
            inode = st.st_ino
            reset()
        }
        if followLog { logHandle = file }
        if st.st_size == offset && boundary.isEmpty { return }
        if st.st_size - offset > limit {
            if offset == 0, header, let head = try? file.read(upToCount: 256 * 1024),
               let end = head.firstIndex(of: 10) { consume(head[..<end]) }
            offset = st.st_size - Int64(limit)
            boundary.removeAll()
            partial.removeAll()
            skipping = true
        }
        // Desktop can truncate and rewrite a log between notifications. Verify
        // the previous boundary in the same read, even if the new log is longer.
        let start = offset - Int64(boundary.count)
        guard (try? file.seek(toOffset: UInt64(start))) != nil,
              let data = try? file.read(upToCount: Int(st.st_size - start)) else { return }
        if !boundary.isEmpty && !data.starts(with: boundary) {
            self = LineTail()
            reset()
            read(url: url, now: now, limit: limit, header: header, followLog: followLog, reset: reset, consume: consume)
            return
        }
        guard data.count > boundary.count else { return }
        touched = now
        offset = start + Int64(data.count)
        partial.append(data.dropFirst(boundary.count))
        if followLog { boundary = Data(data.suffix(256)) }
        var begin = partial.startIndex
        while let end = partial[begin...].firstIndex(of: 10) {
            if !skipping, end > begin { consume(partial[begin..<end]) }
            skipping = false
            begin = end + 1
        }
        partial = Data(partial[begin...])
        if partial.count > limit { partial.removeAll(); skipping = true }
    }
}
