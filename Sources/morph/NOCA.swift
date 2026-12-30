import Foundation

// MARK: - NOCA Integration (NVIDIA Open Computer Agent, macOS Virtual Computer core)
//
// Morph implements NVIDIA NOCA's Planner -> Executor -> Assessor architecture natively
// on macOS inside Morph's strict Virtual Computer (`MorphSandboxBrowser` +
// `MorphVirtualComputer` jailed to `~/.morph/node/`):
//
//   * Planner   — Local Muse (`MuseNOCAPlanner` / `AnthropicMessagesPlanner`,
//                 backed by `MagnitudeClaudeBackend` / `MuseBackend`) by default,
//                 or an explicit OpenAI-compatible endpoint (NVIDIA NIM / vLLM).
//   * Executor  — Virtual Computer surfaces first (`virtual_browser`, `virtual_terminal`,
//                 `virtual_files`, `virtual_clipboard`). Host `desktop` is strictly
//                 gated behind `allowUserDesktop == true` (off by default).
//   * Assessor  — `NOCAEvidenceLedger` + `NOCAAssessor` require verifiable post-mutation
//                 observation before accepting completion, plus a repeat loop guard.
//   * Bridge    — `NOCABridgeClient` connects to an optional user-run NVIDIA NOCA HTTP
//                 service on a supported target.

public enum NOCATarget: String, Sendable, Equatable, Codable, CaseIterable {
    case virtualBrowser = "virtual_browser"
    case virtualTerminal = "virtual_terminal"
    case virtualFiles = "virtual_files"
    case virtualClipboard = "virtual_clipboard"
    case desktop = "desktop"

    /// Backward-compatible alias for `.virtualBrowser`.
    public static let sandboxBrowser: NOCATarget = .virtualBrowser

    public init?(rawValue: String) {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "virtual_browser", "sandbox", "sandbox_browser", "browser":
            self = .virtualBrowser
        case "virtual_terminal", "terminal", "shell":
            self = .virtualTerminal
        case "virtual_files", "files", "file":
            self = .virtualFiles
        case "virtual_clipboard", "clipboard":
            self = .virtualClipboard
        case "desktop":
            self = .desktop
        default:
            return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let target = NOCATarget(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown NOCATarget '\(raw)'")
        }
        self = target
    }

    /// True for all isolated Virtual Computer targets; false only for host `.desktop`.
    public var isVirtualComputer: Bool {
        self != .desktop
    }
}

public enum NOCAActionKind: String, Sendable, Equatable, Codable, CaseIterable {
    case open
    case observe
    case click
    case type
    case key
    case scroll
    case back
    case forward
    case wait
    case snapshot
    case terminal
    case fileRead = "file_read"
    case fileWrite = "file_write"
    case fileList = "file_list"
    case clipboardRead = "clipboard_read"
    case clipboardWrite = "clipboard_write"
    case drag
    case done

    public init?(rawValue: String) {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "open", "navigate", "goto": self = .open
        case "observe", "read", "read_page": self = .observe
        case "click": self = .click
        case "type": self = .type
        case "key", "press_key": self = .key
        case "scroll": self = .scroll
        case "back": self = .back
        case "forward": self = .forward
        case "wait": self = .wait
        case "snapshot", "screenshot": self = .snapshot
        case "terminal", "shell", "run": self = .terminal
        case "file_read", "fileread": self = .fileRead
        case "file_write", "filewrite": self = .fileWrite
        case "file_list", "filelist": self = .fileList
        case "clipboard_read", "clipboardread": self = .clipboardRead
        case "clipboard_write", "clipboardwrite": self = .clipboardWrite
        case "drag": self = .drag
        case "done": self = .done
        default: return nil
        }
    }
}

/// One grounded, validated action proposed by a NOCA planner (or a Lite-mode
/// direct controller request).
public struct NOCAAction: Sendable, Equatable {
    public let kind: NOCAActionKind
    public let target: NOCATarget
    /// URL for `.open` on virtual browser.
    public let url: String?
    /// CSS selector, `[idx]`, or visible text for browser clicks and typing.
    public let selector: String?
    public let text: String?
    /// Optional submit flag for `.type` on virtual browser.
    public let submit: Bool?
    /// Observation ID (`obs-N`) for observation-bound browser actions.
    public let observationID: String?
    /// Coordinates for desktop clicks, scrolls, and drags.
    public let x: Double?
    public let y: Double?
    public let toX: Double?
    public let toY: Double?
    public let deltaX: Int
    public let deltaY: Int
    public let key: String?
    public let milliseconds: Int
    /// Shell command & timeout for `.terminal`.
    public let command: String?
    public let timeoutSeconds: Int?
    /// Jailed path & content for `.fileRead`, `.fileWrite`, `.fileList`, and `.snapshot`.
    public let path: String?
    public let content: String?
    public let answer: String?
    /// Optional flag for `.observe` to attach a downscaled vision screenshot.
    public let includeScreenshot: Bool

    public init(
        kind: NOCAActionKind,
        target: NOCATarget = .virtualBrowser,
        url: String? = nil,
        selector: String? = nil,
        text: String? = nil,
        submit: Bool? = nil,
        observationID: String? = nil,
        x: Double? = nil,
        y: Double? = nil,
        toX: Double? = nil,
        toY: Double? = nil,
        deltaX: Int = 0,
        deltaY: Int = 0,
        key: String? = nil,
        milliseconds: Int = 500,
        command: String? = nil,
        timeoutSeconds: Int? = nil,
        path: String? = nil,
        content: String? = nil,
        answer: String? = nil,
        includeScreenshot: Bool = false
    ) {
        self.kind = kind
        self.target = target
        self.url = url
        self.selector = selector
        self.text = text
        self.submit = submit
        self.observationID = observationID
        self.x = x
        self.y = y
        self.toX = toX
        self.toY = toY
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.key = key
        self.milliseconds = milliseconds
        self.command = command
        self.timeoutSeconds = timeoutSeconds
        self.path = path
        self.content = content
        self.answer = answer
        self.includeScreenshot = includeScreenshot
    }

    /// Stable signature used by the loop guard.
    public var signature: String {
        [
            kind.rawValue, target.rawValue,
            url ?? "", selector ?? "", text ?? "",
            submit.map { $0 ? "1" : "0" } ?? "",
            observationID ?? "",
            command ?? "", path ?? "", content ?? "",
            answer ?? "", key ?? "",
            x.map { String(Int($0)) } ?? "", y.map { String(Int($0)) } ?? "",
            toX.map { String(Int($0)) } ?? "", toY.map { String(Int($0)) } ?? "",
            "\(deltaX),\(deltaY)", "\(milliseconds)"
        ].joined(separator: "|")
    }

    /// Maps this action onto a Morph tool call, or `nil` when handled directly by
    /// `NOCAExecutor` (`wait`, `done`) or invalid for the target (e.g. `.drag` on non-desktop).
    public func toolCall() -> (toolName: String, arguments: [String: JSONValue])? {
        switch kind {
        case .open:
            guard target == .virtualBrowser, let url, !url.isEmpty else { return nil }
            return ("browser_open", ["url": .string(url)])
        case .observe:
            if target == .virtualBrowser {
                return ("browser_read", [:])
            }
            if target == .desktop {
                return ("inspect_ui_elements", [:])
            }
            return nil
        case .click:
            if target == .virtualBrowser {
                guard let selector, !selector.isEmpty else { return nil }
                var args: [String: JSONValue] = ["target": .string(selector)]
                if let observationID, !observationID.isEmpty {
                    args["observation_id"] = .string(observationID)
                }
                return ("browser_click", args)
            }
            guard target == .desktop, let x, let y else { return nil }
            return ("mouse_click", ["x": .double(x), "y": .double(y)])
        case .type:
            guard let text, !text.isEmpty else { return nil }
            if target == .virtualBrowser {
                guard let selector, !selector.isEmpty else { return nil }
                var args: [String: JSONValue] = [
                    "selector": .string(selector),
                    "text": .string(text)
                ]
                if let submit {
                    args["submit"] = .bool(submit)
                }
                if let observationID, !observationID.isEmpty {
                    args["observation_id"] = .string(observationID)
                }
                return ("browser_type", args)
            }
            guard target == .desktop else { return nil }
            return ("type_text", ["text": .string(text)])
        case .key:
            guard let key, !key.isEmpty else { return nil }
            if target == .virtualBrowser {
                return ("browser_press_key", ["key": .string(key)])
            }
            guard target == .desktop else { return nil }
            return ("press_key", ["key": .string(key)])
        case .scroll:
            if target == .virtualBrowser {
                return ("browser_scroll", ["delta_y": .int(deltaY)])
            }
            guard target == .desktop else { return nil }
            return ("scroll", ["delta_x": .int(deltaX), "delta_y": .int(deltaY)])
        case .back:
            guard target == .virtualBrowser else { return nil }
            return ("browser_back", [:])
        case .forward:
            guard target == .virtualBrowser else { return nil }
            return ("noca_forward", [:])
        case .snapshot:
            guard target == .virtualBrowser else { return nil }
            var args: [String: JSONValue] = [:]
            if let path, !path.isEmpty { args["path"] = .string(path) }
            return ("browser_snapshot", args)
        case .terminal:
            guard target == .virtualTerminal, let command, !command.isEmpty else { return nil }
            var args: [String: JSONValue] = ["command": .string(command)]
            if let timeoutSeconds { args["timeout"] = .int(timeoutSeconds) }
            return ("noca_terminal", args)
        case .fileRead:
            guard target == .virtualFiles, let path, !path.isEmpty else { return nil }
            return ("noca_file_read", ["path": .string(path)])
        case .fileWrite:
            guard target == .virtualFiles, let path, !path.isEmpty, let content else { return nil }
            return ("noca_file_write", ["path": .string(path), "content": .string(content)])
        case .fileList:
            guard target == .virtualFiles else { return nil }
            var args: [String: JSONValue] = [:]
            if let path, !path.isEmpty { args["path"] = .string(path) }
            return ("noca_file_list", args)
        case .clipboardRead:
            guard target == .virtualClipboard else { return nil }
            return ("noca_clipboard_read", [:])
        case .clipboardWrite:
            guard target == .virtualClipboard, let text else { return nil }
            return ("noca_clipboard_write", ["text": .string(text)])
        case .drag:
            guard target == .desktop, let x, let y, let toX, let toY else { return nil }
            return ("mouse_drag", [
                "from_x": .double(x), "from_y": .double(y),
                "to_x": .double(toX), "to_y": .double(toY)
            ])
        case .wait, .done:
            return nil
        }
    }

    /// Mutating actions require post-mutation evidence before completion (assessor step).
    public var isMutating: Bool {
        switch kind {
        case .open, .click, .type, .key, .scroll, .back, .forward, .drag, .terminal, .fileWrite, .clipboardWrite:
            return true
        case .observe, .wait, .snapshot, .fileRead, .fileList, .clipboardRead, .done:
            return false
        }
    }
}

// MARK: - Parsing & validation

public enum NOCAParseError: Error, LocalizedError, Equatable {
    case invalidJSON
    case unknownAction(String)
    case missingField(String)
    case invalidCoordinate
    case invalidTarget(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON: return "NOCA planner returned non-JSON output."
        case .unknownAction(let name): return "Unknown NOCA action '\(name)'."
        case .missingField(let field): return "NOCA action is missing required field '\(field)'."
        case .invalidCoordinate: return "NOCA action has a non-finite or out-of-range coordinate."
        case .invalidTarget(let value): return "Unknown NOCA target '\(value)'."
        }
    }
}

public enum NOCAActionParser {
    /// Strips optional markdown code fences (```` ```json ... ``` ````) around JSON payloads.
    public static func stripMarkdownFences(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeFirst()
        }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses one planner turn: `{"action":"click","target":"virtual_browser","selector":"#go"}`
    /// Accepts legacy `"sandbox"` target as `.virtualBrowser`, strips markdown fences, and validates required fields.
    public static func parse(_ raw: String) throws -> NOCAAction {
        let cleaned = stripMarkdownFences(raw)
        guard let data = cleaned.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NOCAParseError.invalidJSON
        }

        guard let actionName = (obj["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !actionName.isEmpty else {
            throw NOCAParseError.invalidJSON
        }
        guard let kind = NOCAActionKind(rawValue: actionName) else {
            throw NOCAParseError.unknownAction(actionName)
        }

        let target: NOCATarget
        if let rawTarget = obj["target"] as? String, !rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normalized = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let parsedTarget = NOCATarget(rawValue: normalized) else {
                throw NOCAParseError.invalidTarget(normalized)
            }
            target = parsedTarget
        } else {
            switch kind {
            case .terminal: target = .virtualTerminal
            case .fileRead, .fileWrite, .fileList: target = .virtualFiles
            case .clipboardRead, .clipboardWrite: target = .virtualClipboard
            default: target = .virtualBrowser
            }
        }

        func str(_ key: String) -> String? {
            guard let value = obj[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }
        func rawStr(_ key: String) -> String? {
            obj[key] as? String
        }
        func boolValue(_ key: String) -> Bool? {
            if let b = obj[key] as? Bool { return b }
            if let n = obj[key] as? NSNumber { return n.boolValue }
            if let s = obj[key] as? String {
                let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if low == "true" || low == "1" { return true }
                if low == "false" || low == "0" { return false }
            }
            return nil
        }
        func num(_ key: String) -> Double? {
            if let n = obj[key] as? NSNumber { return n.doubleValue }
            if let s = obj[key] as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return nil
        }
        func intValue(_ key: String, default def: Int) -> Int {
            if let n = obj[key] as? NSNumber { return n.intValue }
            if let s = obj[key] as? String, let v = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return v }
            return def
        }
        func coordinate(_ key: String, required: Bool) throws -> Double? {
            guard let value = num(key) else {
                if required { throw NOCAParseError.missingField(key) }
                return nil
            }
            guard value.isFinite, abs(value) <= 10_000 else { throw NOCAParseError.invalidCoordinate }
            return value
        }

        switch kind {
        case .open:
            guard let url = str("url") else { throw NOCAParseError.missingField("url") }
            return NOCAAction(kind: kind, target: target, url: url)
        case .observe:
            return NOCAAction(
                kind: kind,
                target: target,
                includeScreenshot: boolValue("include_screenshot") ?? false
            )
        case .done:
            return NOCAAction(kind: kind, target: target, answer: str("answer"))
        case .back, .forward:
            return NOCAAction(kind: kind, target: target)
        case .snapshot:
            return NOCAAction(kind: kind, target: target, path: str("path"))
        case .click:
            if target == .virtualBrowser {
                guard let selector = str("selector") ?? str("text") else { throw NOCAParseError.missingField("selector") }
                return NOCAAction(
                    kind: kind,
                    target: target,
                    selector: selector,
                    observationID: str("observation_id") ?? str("observationID")
                )
            }
            return NOCAAction(
                kind: kind,
                target: target,
                x: try coordinate("x", required: true),
                y: try coordinate("y", required: true)
            )
        case .type:
            guard let text = str("text") else { throw NOCAParseError.missingField("text") }
            if target == .virtualBrowser {
                guard let selector = str("selector") else { throw NOCAParseError.missingField("selector") }
                return NOCAAction(
                    kind: kind,
                    target: target,
                    selector: selector,
                    text: text,
                    submit: boolValue("submit"),
                    observationID: str("observation_id") ?? str("observationID")
                )
            }
            return NOCAAction(
                kind: kind,
                target: target,
                selector: str("selector"),
                text: text,
                submit: boolValue("submit")
            )
        case .key:
            guard let key = str("key") else { throw NOCAParseError.missingField("key") }
            return NOCAAction(kind: kind, target: target, key: key)
        case .scroll:
            return NOCAAction(
                kind: kind,
                target: target,
                x: try coordinate("x", required: false),
                y: try coordinate("y", required: false),
                deltaX: intValue("delta_x", default: 0),
                deltaY: intValue("delta_y", default: 0)
            )
        case .drag:
            return NOCAAction(
                kind: kind,
                target: target,
                x: try coordinate("x", required: true),
                y: try coordinate("y", required: true),
                toX: try coordinate("to_x", required: true),
                toY: try coordinate("to_y", required: true)
            )
        case .wait:
            return NOCAAction(
                kind: kind,
                target: target,
                milliseconds: max(0, min(intValue("milliseconds", default: 500), 30_000))
            )
        case .terminal:
            guard let command = str("command") else { throw NOCAParseError.missingField("command") }
            let timeout = obj["timeout"] != nil ? max(1, min(intValue("timeout", default: 30), 60)) : nil
            return NOCAAction(kind: kind, target: target, command: command, timeoutSeconds: timeout)
        case .fileRead:
            guard let path = str("path") else { throw NOCAParseError.missingField("path") }
            return NOCAAction(kind: kind, target: target, path: path)
        case .fileWrite:
            guard let path = str("path") else { throw NOCAParseError.missingField("path") }
            guard let content = rawStr("content") else { throw NOCAParseError.missingField("content") }
            return NOCAAction(kind: kind, target: target, path: path, content: content)
        case .fileList:
            return NOCAAction(kind: kind, target: target, path: str("path"))
        case .clipboardRead:
            return NOCAAction(kind: kind, target: target)
        case .clipboardWrite:
            guard let text = rawStr("text") else { throw NOCAParseError.missingField("text") }
            return NOCAAction(kind: kind, target: target, text: text)
        }
    }
}

// MARK: - Evidence Ledger & Assessor (Evidence-Before-Done)

/// One immutable evidence record captured during a NOCA run.
public struct NOCAEvidenceEntry: Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let toolName: String
    public let target: NOCATarget
    public let observationID: String?
    public let summary: String
    public let isMutation: Bool
    public let succeeded: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        toolName: String,
        target: NOCATarget,
        observationID: String? = nil,
        summary: String,
        isMutation: Bool,
        succeeded: Bool
    ) {
        self.id = id
        self.timestamp = timestamp
        self.toolName = toolName
        self.target = target
        self.observationID = observationID
        self.summary = summary
        self.isMutation = isMutation
        self.succeeded = succeeded
    }
}

/// Tracks immutable observations and mutations across a NOCA run so `NOCAAssessor`
/// can verify that every mutation is followed by post-mutation evidence before `done`.
public struct NOCAEvidenceLedger: Sendable, Equatable {
    public private(set) var entries: [NOCAEvidenceEntry] = []
    public private(set) var hasPendingUnverifiedMutation: Bool = false
    public private(set) var lastObservationID: String?

    public init() {}

    public var verifiedObservationCount: Int {
        entries.filter { !$0.isMutation && $0.succeeded }.count
    }

    public var mutationCount: Int {
        entries.filter { $0.isMutation && $0.succeeded }.count
    }

    public mutating func recordObservation(
        toolName: String,
        target: NOCATarget = .virtualBrowser,
        observationID: String? = nil,
        summary: String,
        succeeded: Bool = true
    ) {
        let extractedID = observationID ?? Self.extractObservationID(from: summary)
        entries.append(NOCAEvidenceEntry(
            toolName: toolName,
            target: target,
            observationID: extractedID,
            summary: String(summary.prefix(400)),
            isMutation: false,
            succeeded: succeeded
        ))
        if succeeded {
            hasPendingUnverifiedMutation = false
            if let extractedID {
                lastObservationID = extractedID
            }
        }
    }

    public mutating func recordMutation(
        toolName: String,
        target: NOCATarget = .virtualBrowser,
        summary: String,
        succeeded: Bool = true
    ) {
        entries.append(NOCAEvidenceEntry(
            toolName: toolName,
            target: target,
            observationID: nil,
            summary: String(summary.prefix(400)),
            isMutation: true,
            succeeded: succeeded
        ))
        if succeeded {
            hasPendingUnverifiedMutation = true
        }
    }

    public mutating func recordAction(_ action: NOCAAction, result: AgentToolResult) {
        let name = action.toolCall()?.toolName ?? "noca_\(action.kind.rawValue)"
        if action.isMutating {
            recordMutation(toolName: name, target: action.target, summary: result.output, succeeded: result.success)
        } else if action.kind != .wait && action.kind != .done {
            recordObservation(toolName: name, target: action.target, summary: result.output, succeeded: result.success)
        }
    }

    public mutating func reset() {
        entries.removeAll()
        hasPendingUnverifiedMutation = false
        lastObservationID = nil
    }

    /// Extracts `obs-N` from `[observation_id: obs-N]` markers returned by `MorphSandboxBrowser`.
    public static func extractObservationID(from text: String) -> String? {
        let pattern = #"\[observation_id:\s*(obs-\d+)\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }
}

public struct NOCAAssessment: Sendable, Equatable {
    public let approved: Bool
    public let verified: Bool
    public let reason: String

    public init(approved: Bool, verified: Bool, reason: String) {
        self.approved = approved
        self.verified = verified
        self.reason = reason
    }
}

/// No-tool Assessor that gates completion (`done` / final answer) on verifiable evidence.
public enum NOCAAssessor {
    public static func assessCompletion(
        proposedAnswer: String,
        ledger: NOCAEvidenceLedger,
        requiresEvidenceForMutations: Bool = true
    ) -> NOCAAssessment {
        let trimmed = proposedAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NOCAAssessment(
                approved: false,
                verified: false,
                reason: "Cannot complete with an empty answer."
            )
        }
        if requiresEvidenceForMutations && ledger.hasPendingUnverifiedMutation {
            return NOCAAssessment(
                approved: false,
                verified: false,
                reason: "Unverified mutation pending: re-observe the Virtual Computer state (noca_observe / noca_file_read) before finishing."
            )
        }
        if ledger.verifiedObservationCount > 0 {
            return NOCAAssessment(
                approved: true,
                verified: true,
                reason: "Verified against \(ledger.verifiedObservationCount) observation(s)."
            )
        }
        return NOCAAssessment(
            approved: true,
            verified: false,
            reason: "No tool mutations were performed."
        )
    }
}

// MARK: - Planner

public protocol NOCAPlanner: Sendable {
    func plan(goal: String, observation: String, history: [String], screenshotBase64: String?) async throws -> NOCAAction
}

public extension NOCAPlanner {
    func plan(goal: String, observation: String, history: [String]) async throws -> NOCAAction {
        try await plan(goal: goal, observation: observation, history: history, screenshotBase64: nil)
    }
}

public enum NOCAPlannerError: Error, LocalizedError {
    case httpError(Int, String)
    case invalidResponse(String)
    case emptyModel

    public var errorDescription: String? {
        switch self {
        case .httpError(let code, let message): return "NOCA planner HTTP \(code): \(message)"
        case .invalidResponse(let detail): return "Invalid NOCA planner response: \(detail)"
        case .emptyModel: return "No NOCA planner model configured."
        }
    }
}

private enum NOCAPlannerPrompts {
    static let systemPrompt = """
    You are Morph's NOCA planner operating inside Morph's isolated Virtual Computer. Return EXACTLY ONE JSON object, nothing else.
    Actions:
    - Virtual Browser ("target":"virtual_browser"):
      {"action":"open","target":"virtual_browser","url":"https://..."}
      {"action":"observe","target":"virtual_browser"}
      {"action":"click","target":"virtual_browser","selector":"[0]","observation_id":"obs-1"}
      {"action":"type","target":"virtual_browser","selector":"[1]","text":"...","submit":true,"observation_id":"obs-1"}
      {"action":"key","target":"virtual_browser","key":"Enter"}
      {"action":"scroll","target":"virtual_browser","delta_y":500}
      {"action":"back","target":"virtual_browser"} / {"action":"forward","target":"virtual_browser"}
      {"action":"snapshot","target":"virtual_browser"}
    - Virtual Terminal ("target":"virtual_terminal"): {"action":"terminal","target":"virtual_terminal","command":"..."}
    - Virtual Files ("target":"virtual_files"): {"action":"file_read","path":"..."} | {"action":"file_write","path":"...","content":"..."} | {"action":"file_list","path":"."}
    - Virtual Clipboard ("target":"virtual_clipboard"): {"action":"clipboard_read"} | {"action":"clipboard_write","text":"..."}
    - Control: {"action":"wait","milliseconds":500} | {"action":"done","answer":"..."}
    Rules:
    - Stay strictly inside the Virtual Computer. Never invent selectors or observation_ids.
    - Always observe before clicking/typing by index, and always re-observe after mutating before returning "done".
    """

    static func userPrompt(goal: String, observation: String, history: [String]) -> String {
        """
        Goal: \(goal)
        Recent actions:
        \(history.isEmpty ? "(none)" : history.joined(separator: "\n"))
        Latest observation:
        \(observation.isEmpty ? "(no observation yet — observe first)" : observation)
        """
    }
}

/// OpenAI-compatible planner (NVIDIA NIM, local OpenAI proxy, or any compatible
/// endpoint). Asks for exactly one JSON action per turn. The API key is
/// resolved from `MORPH_NOCA_API_KEY` / `NVIDIA_API_KEY` via `MorphSecrets`
/// and is never persisted.
public struct OpenAICompatiblePlanner: NOCAPlanner {
    public typealias Transport = @Sendable (_ request: URLRequest) async throws -> (Data, URLResponse)

    public let baseURL: URL
    public let model: String
    private let transport: Transport

    public init(baseURL: URL, model: String, transport: Transport? = nil) {
        self.baseURL = baseURL
        self.model = model
        self.transport = transport ?? { request in
            try await URLSession.shared.data(for: request)
        }
    }

    public func plan(
        goal: String,
        observation: String,
        history: [String],
        screenshotBase64: String? = nil
    ) async throws -> NOCAAction {
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NOCAPlannerError.emptyModel
        }
        var url = baseURL
        if !url.path().hasSuffix("/v1") {
            url.appendPathComponent("v1")
        }
        url.appendPathComponent("chat/completions")

        let userText = NOCAPlannerPrompts.userPrompt(goal: goal, observation: observation, history: history)
        let userContent: Any
        if let screenshotBase64, !screenshotBase64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            userContent = [
                ["type": "text", "text": userText],
                ["type": "image_url", "image_url": ["url": "data:image/png;base64,\(screenshotBase64)"]]
            ]
        } else {
            userContent = userText
        }

        let body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": NOCAPlannerPrompts.systemPrompt],
                ["role": "user", "content": userContent]
            ]
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = MorphSecrets.value(env: "MORPH_NOCA_API_KEY", plistKey: "MORPH_NOCA_API_KEY")
            ?? MorphSecrets.value(env: "NVIDIA_API_KEY", plistKey: "NVIDIA_API_KEY") {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse else {
            throw NOCAPlannerError.invalidResponse("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw NOCAPlannerError.httpError(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NOCAPlannerError.invalidResponse("missing choices[0].message.content")
        }
        return try NOCAActionParser.parse(content)
    }
}

/// Primary NOCA planner backed by local Muse (`MagnitudeClaudeBackend` / `MuseBackend`,
/// Anthropic-compatible Messages API). Always selected by default when `config.plannerModel`
/// is empty, auto-discovering the served model via `/v1/models` if `defaultModel` is unset.
public struct MuseNOCAPlanner: NOCAPlanner {
    public let backend: MagnitudeClaudeBackend

    public init(backend: MagnitudeClaudeBackend = MagnitudeClaudeBackend()) {
        self.backend = backend
    }

    public func plan(
        goal: String,
        observation: String,
        history: [String],
        screenshotBase64: String? = nil
    ) async throws -> NOCAAction {
        // Pass defaultModel ?? "" so MagnitudeClaudeBackend auto-discovers via /v1/models when env is unset.
        let model = backend.defaultModel ?? ""
        let userText = NOCAPlannerPrompts.userPrompt(goal: goal, observation: observation, history: history)
        let images: [String]? = screenshotBase64.flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : [trimmed]
        }

        let response = try await backend.chat(
            model: model,
            messages: [
                OllamaChatMessage(role: "system", content: NOCAPlannerPrompts.systemPrompt),
                OllamaChatMessage(role: "user", content: userText, images: images)
            ],
            tools: nil,
            think: false
        )
        let content = response.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { throw NOCAParseError.invalidJSON }
        return try NOCAActionParser.parse(content)
    }
}

/// Backward-compatible alias for `MuseNOCAPlanner`.
public typealias AnthropicMessagesPlanner = MuseNOCAPlanner

/// Resolves the NOCA planner for the current configuration: an explicit
/// OpenAI-compatible model wins; otherwise local Muse (`MuseNOCAPlanner`) is
/// ALWAYS returned as the default planner (even without `MUSE_LOCAL_MODEL` env).
public enum NOCAPlannerFactory {
    /// Fallback OpenAI-compatible endpoint exposed by local Magnitude when `plannerModel`
    /// is specified without a custom `baseURLString`.
    public static let defaultOpenAICompatibleBaseURL = URL(string: "http://127.0.0.1:10100/inference/v1")!

    public static func makePlanner(config: NOCAConfig) -> (any NOCAPlanner)? {
        let explicitModel = config.plannerModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicitModel.isEmpty {
            let baseURL = config.baseURL ?? defaultOpenAICompatibleBaseURL
            return OpenAICompatiblePlanner(baseURL: baseURL, model: explicitModel)
        }
        return MuseNOCAPlanner()
    }
}

/// Lite mode (mirrors NOCA's model-free controller): a caller-supplied
/// structured request maps directly to an action without any model call.
public enum NOCALite {
    public static func action(kind: String, target: String = "virtual_browser", fields: [String: String]) throws -> NOCAAction {
        var obj: [String: Any] = ["action": kind, "target": target]
        let stringOnlyKeys: Set<String> = [
            "url", "selector", "text", "key", "answer", "command", "path", "content", "observation_id", "observationID"
        ]
        for (key, value) in fields {
            if key == "submit" {
                let low = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                obj[key] = (low == "true" || low == "1")
            } else if let n = Double(value), !stringOnlyKeys.contains(key) {
                obj[key] = n
            } else {
                obj[key] = value
            }
        }
        let data = try JSONSerialization.data(withJSONObject: obj)
        let raw = String(decoding: data, as: UTF8.self)
        return try NOCAActionParser.parse(raw)
    }
}

// MARK: - Engine (loop guard + execution)

public enum NOCAEngineError: Error, LocalizedError {
    case repeatedAction(String, Int)
    case desktopDisabled
    case noToolMapping(NOCAAction)

    public var errorDescription: String? {
        switch self {
        case .repeatedAction(let sig, let count):
            return "NOCA loop guard: action '\(sig)' repeated \(count) times without progress."
        case .desktopDisabled:
            return "NOCA desktop actions are disabled. Morph runs inside its isolated Virtual Computer."
        case .noToolMapping(let action):
            return "No executor mapping for NOCA action \(action.kind.rawValue) on \(action.target.rawValue)."
        }
    }
}

public struct NOCAEngine: Sendable {
    public let planner: any NOCAPlanner
    public let allowUserDesktop: Bool
    public let repeatLimit: Int
    public private(set) var ledger: NOCAEvidenceLedger = NOCAEvidenceLedger()
    private var lastSignature: String?
    private var repeatCount: Int = 0

    public init(planner: any NOCAPlanner, allowUserDesktop: Bool = false, repeatLimit: Int = 3) {
        self.planner = planner
        self.allowUserDesktop = allowUserDesktop
        self.repeatLimit = max(2, repeatLimit)
    }

    /// Records an action and throws when the same action repeats too often —
    /// the assessor-style halt that keeps the agent from spinning forever.
    public mutating func record(_ action: NOCAAction) throws {
        if action.signature == lastSignature {
            repeatCount += 1
        } else {
            lastSignature = action.signature
            repeatCount = 1
        }
        if repeatCount >= repeatLimit {
            throw NOCAEngineError.repeatedAction(action.signature, repeatCount)
        }
    }

    /// Records execution evidence into the engine's ledger.
    public mutating func recordEvidence(for action: NOCAAction, result: AgentToolResult) {
        ledger.recordAction(action, result: result)
    }

    /// Assesses whether a proposed completion answer passes evidence-before-done verification.
    public func assessCompletion(proposedAnswer: String) -> NOCAAssessment {
        NOCAAssessor.assessCompletion(proposedAnswer: proposedAnswer, ledger: ledger)
    }

    public func nextAction(
        goal: String,
        observation: String,
        history: [String],
        screenshotBase64: String? = nil
    ) async throws -> NOCAAction {
        try await planner.plan(
            goal: goal,
            observation: observation,
            history: history,
            screenshotBase64: screenshotBase64
        )
    }
}

/// Executes a validated NOCA action inside Morph's Virtual Computer (`MorphSandboxBrowser`
/// and `MorphVirtualComputer`). Desktop actions are strictly refused unless `allowUserDesktop`
/// is true.
public enum NOCAExecutor {
    public static func execute(
        _ action: NOCAAction,
        allowUserDesktop: Bool = false,
        brainStore: SecondBrainStore = .shared
    ) async -> AgentToolResult {
        // Strict Virtual Computer posture: refuse *every* desktop action
        // (including observe) unless the user explicitly opted into desktop control.
        if action.target == .desktop && !allowUserDesktop {
            return AgentToolResult(success: false, output: NOCAEngineError.desktopDisabled.localizedDescription)
        }

        switch action.kind {
        case .done:
            return AgentToolResult(success: true, output: action.answer ?? "Completed.")
        case .wait:
            try? await Task.sleep(nanoseconds: UInt64(max(0, action.milliseconds)) * 1_000_000)
            return AgentToolResult(success: true, output: "Waited \(action.milliseconds)ms.")

        // Virtual Browser actions executed directly against MorphSandboxBrowser
        case .open where action.target == .virtualBrowser:
            guard let url = action.url, !url.isEmpty else {
                return AgentToolResult(success: false, output: NOCAEngineError.noToolMapping(action).localizedDescription)
            }
            let (ok, summary) = await MorphSandboxBrowser.shared.open(urlString: url)
            return AgentToolResult(success: ok, output: summary)
        case .observe where action.target == .virtualBrowser:
            let (ok, summary) = await MorphSandboxBrowser.shared.readPage()
            var images: [String]? = nil
            if ok && action.includeScreenshot,
               let base64 = await MorphSandboxBrowser.shared.captureVisionBase64() {
                images = [base64]
            }
            return AgentToolResult(success: ok, output: summary, images: images)
        case .click where action.target == .virtualBrowser:
            guard let selector = action.selector, !selector.isEmpty else {
                return AgentToolResult(success: false, output: NOCAEngineError.noToolMapping(action).localizedDescription)
            }
            let (ok, summary) = await MorphSandboxBrowser.shared.click(target: selector, observationID: action.observationID)
            return AgentToolResult(success: ok, output: summary)
        case .type where action.target == .virtualBrowser:
            guard let selector = action.selector, !selector.isEmpty, let text = action.text else {
                return AgentToolResult(success: false, output: NOCAEngineError.noToolMapping(action).localizedDescription)
            }
            let (ok, summary) = await MorphSandboxBrowser.shared.typeText(
                selector: selector,
                text: text,
                submit: action.submit ?? false,
                observationID: action.observationID
            )
            return AgentToolResult(success: ok, output: summary)
        case .key where action.target == .virtualBrowser:
            guard let key = action.key, !key.isEmpty else {
                return AgentToolResult(success: false, output: NOCAEngineError.noToolMapping(action).localizedDescription)
            }
            let (ok, summary) = await MorphSandboxBrowser.shared.pressKey(key: key)
            return AgentToolResult(success: ok, output: summary)
        case .scroll where action.target == .virtualBrowser:
            let (ok, summary) = await MorphSandboxBrowser.shared.scroll(deltaY: action.deltaY)
            return AgentToolResult(success: ok, output: summary)
        case .back where action.target == .virtualBrowser:
            let (ok, summary) = await MorphSandboxBrowser.shared.goBack()
            return AgentToolResult(success: ok, output: summary)
        case .forward where action.target == .virtualBrowser:
            let (ok, summary) = await MorphSandboxBrowser.shared.goForward()
            return AgentToolResult(success: ok, output: summary)
        case .snapshot where action.target == .virtualBrowser:
            let (ok, _, summary) = await MorphSandboxBrowser.shared.captureSnapshot(toPath: action.path)
            var images: [String]? = nil
            if ok, let base64 = await MorphSandboxBrowser.shared.captureVisionBase64() {
                images = [base64]
            }
            return AgentToolResult(success: ok, output: summary, images: images)

        // Virtual Terminal, Files, and Clipboard executed strictly inside ~/.morph/node/
        case .terminal where action.target == .virtualTerminal:
            guard let command = action.command, !command.isEmpty else {
                return AgentToolResult(success: false, output: NOCAEngineError.noToolMapping(action).localizedDescription)
            }
            let timeout = TimeInterval(action.timeoutSeconds ?? 30)
            let (ok, output) = MorphVirtualComputer.runVirtualTerminal(command: command, timeout: timeout)
            return AgentToolResult(success: ok, output: output)
        case .fileRead where action.target == .virtualFiles:
            guard let path = action.path, !path.isEmpty else {
                return AgentToolResult(success: false, output: NOCAEngineError.noToolMapping(action).localizedDescription)
            }
            let (ok, output) = MorphVirtualComputer.readVirtualFile(path: path)
            return AgentToolResult(success: ok, output: output)
        case .fileWrite where action.target == .virtualFiles:
            guard let path = action.path, !path.isEmpty, let content = action.content else {
                return AgentToolResult(success: false, output: NOCAEngineError.noToolMapping(action).localizedDescription)
            }
            let (ok, output) = MorphVirtualComputer.writeVirtualFile(path: path, content: content)
            return AgentToolResult(success: ok, output: output)
        case .fileList where action.target == .virtualFiles:
            let (ok, output) = MorphVirtualComputer.listVirtualFiles(path: action.path)
            return AgentToolResult(success: ok, output: output)
        case .clipboardRead where action.target == .virtualClipboard:
            let (ok, output) = MorphVirtualComputer.readVirtualClipboard()
            return AgentToolResult(success: ok, output: output)
        case .clipboardWrite where action.target == .virtualClipboard:
            guard let text = action.text else {
                return AgentToolResult(success: false, output: NOCAEngineError.noToolMapping(action).localizedDescription)
            }
            let (ok, output) = MorphVirtualComputer.writeVirtualClipboard(text: text)
            return AgentToolResult(success: ok, output: output)

        default:
            guard let call = action.toolCall() else {
                return AgentToolResult(success: false, output: NOCAEngineError.noToolMapping(action).localizedDescription)
            }
            return await AgentToolRegistry.execute(
                toolName: call.toolName,
                arguments: call.arguments,
                brainStore: brainStore,
                allowUserDesktop: allowUserDesktop
            )
        }
    }
}

// MARK: - External NOCA bridge (real NVIDIA CLI/agent on a supported target)

public struct NOCABridgeClient: Sendable {
    public let baseURL: URL
    public let timeoutInterval: TimeInterval

    public init(baseURL: URL, timeoutInterval: TimeInterval = 20) {
        self.baseURL = baseURL
        self.timeoutInterval = timeoutInterval
    }

    /// POSTs `{goal, observation, history}` to `POST /v1/plan` on the
    /// user-run NOCA service and parses the returned JSON action with the
    /// same strict parser as local planners. Disabled when no URL is set.
    public func plan(goal: String, observation: String, history: [String]) async throws -> NOCAAction {
        var url = baseURL
        url.appendPathComponent("v1")
        url.appendPathComponent("plan")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "goal": goal, "observation": observation, "history": history
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NOCAPlannerError.httpError((response as? HTTPURLResponse)?.statusCode ?? -1,
                                             String(decoding: data, as: UTF8.self))
        }
        return try NOCAActionParser.parse(String(decoding: data, as: UTF8.self))
    }
}

// MARK: - Configuration

public struct NOCAConfig: Sendable, Equatable {
    /// On by default: Morph runs as a NOCA-style planner→executor→assessor agent
    /// strictly inside its Virtual Computer. `allowUserDesktop` stays off until
    /// explicitly opted in.
    public var enabled: Bool = true
    /// Optional OpenAI-compatible base URL override (e.g. NVIDIA NIM or local vLLM).
    /// Empty by default = use local Muse (`MuseNOCAPlanner`).
    public var baseURLString: String = ""
    public var plannerModel: String = ""
    public var executorModel: String = ""
    public var allowUserDesktop: Bool = false
    public var requireApprovalForDesktopActions: Bool = true
    /// Optional URL of a user-run NVIDIA NOCA service (Go CLI + Python agent)
    /// on a supported target. Empty = local planner only.
    public var externalBridgeURLString: String = ""

    public init() {}

    public var baseURL: URL? {
        let value = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : URL(string: value)
    }

    public var externalBridgeURL: URL? {
        let value = externalBridgeURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : URL(string: value)
    }
}

// Thread-safe store: `_config` is guarded by `lock` for non-isolated readers
// (`snapshotConfig()` / `isEnabled`), while `@Published var config` updates are
// always dispatched onto `@MainActor`.
public final class NOCAStore: ObservableObject, @unchecked Sendable {
    public static let shared = NOCAStore()

    @Published public private(set) var config: NOCAConfig

    private static let defaultsKey = "com.morph.noca.config"
    private let lock = NSLock()
    private var storedConfig: NOCAConfig

    public init(config: NOCAConfig? = nil) {
        let initial: NOCAConfig
        if let config {
            initial = config
        } else if !MorphEnvironment.isTestingEnvironment,
                  let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
                  let decoded = try? JSONDecoder().decode(NOCAConfig.self, from: data) {
            initial = decoded
        } else {
            initial = NOCAConfig()
        }
        self.storedConfig = initial
        self.config = initial
    }

    /// Thread-safe snapshot of the current NOCA configuration.
    public func snapshotConfig() -> NOCAConfig {
        lock.lock()
        defer { lock.unlock() }
        return storedConfig
    }

    public var isEnabled: Bool {
        snapshotConfig().enabled
    }

    public func update(_ mutate: (inout NOCAConfig) -> Void) {
        lock.lock()
        var next = storedConfig
        mutate(&next)
        storedConfig = next
        lock.unlock()

        if !MorphEnvironment.isTestingEnvironment,
           let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }

        if Thread.isMainThread {
            self.config = next
        } else {
            Task { @MainActor [weak self] in
                self?.config = next
            }
        }
    }
}

// NOCAConfig needs Codable for persistence; keep the conformance here so the
// struct stays easy to read above.
extension NOCAConfig: Codable {}
