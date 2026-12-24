import Foundation

// MARK: - NOCA Integration (NVIDIA Open Computer Agent, macOS adaptation)
//
// NVIDIA's NOCA (github.com/NVIDIA/NOCA) is a Go CLI + Python (Pydantic AI)
// computer-use agent that runs inside an NVIDIA OpenShell sandbox and drives a
// target machine over SSH target services, using OpenAI-compatible planner /
// executor models. It does not ship a macOS/Apple Silicon target service or
// bundled model weights, so Morph does not pretend to run NOCA natively on the
// Mac. Instead Morph implements the same architecture natively:
//
//   * Planner  — OpenAI-compatible chat completions (local Ollama by default,
//                or an NVIDIA NIM / any OpenAI-compatible endpoint), returning
//                one strict-JSON grounded action per turn.
//   * Executor — Morph's existing executors: `MorphSandboxBrowser` (isolated
//                mini-computer) first, `OSAutomationTools` (Accessibility /
//                CGEvent) only when the user enables user-desktop control.
//   * Approvals — NOCA-style configurable approvals, reusing AgentRunner's
//                pending-approval flow; desktop actions require approval.
//   * Assessor / loop guard — repeated identical actions halt the run.
//
// `NOCABridgeClient` is the honest path to real NOCA: point it at a local
// HTTP endpoint you run yourself from NVIDIA's CLI/agent on a supported
// target, and Morph maps its JSON actions onto the same executor.

public enum NOCATarget: String, Sendable, Equatable, Codable {
    case sandboxBrowser = "sandbox"
    case desktop = "desktop"
}

public enum NOCAActionKind: String, Sendable, Equatable, Codable {
    case observe
    case click
    case type
    case key
    case scroll
    case drag
    case wait
    case done
}

/// One grounded, validated action proposed by a NOCA planner (or a Lite-mode
/// direct controller request).
public struct NOCAAction: Sendable, Equatable {
    public let kind: NOCAActionKind
    public let target: NOCATarget
    /// CSS selector / visible text for browser clicks and typing; (x, y) for
    /// desktop clicks and scrolls. Only the fields relevant to `kind` are set.
    public let selector: String?
    public let text: String?
    public let x: Double?
    public let y: Double?
    public let toX: Double?
    public let toY: Double?
    public let deltaX: Int
    public let deltaY: Int
    public let key: String?
    public let milliseconds: Int
    public let answer: String?

    public init(
        kind: NOCAActionKind,
        target: NOCATarget = .sandboxBrowser,
        selector: String? = nil,
        text: String? = nil,
        x: Double? = nil,
        y: Double? = nil,
        toX: Double? = nil,
        toY: Double? = nil,
        deltaX: Int = 0,
        deltaY: Int = 0,
        key: String? = nil,
        milliseconds: Int = 500,
        answer: String? = nil
    ) {
        self.kind = kind
        self.target = target
        self.selector = selector
        self.text = text
        self.x = x
        self.y = y
        self.toX = toX
        self.toY = toY
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.key = key
        self.milliseconds = milliseconds
        self.answer = answer
    }

    /// Stable signature used by the loop guard.
    public var signature: String {
        [
            kind.rawValue, target.rawValue,
            selector ?? "", text ?? "", answer ?? "", key ?? "",
            x.map { String(Int($0)) } ?? "", y.map { String(Int($0)) } ?? "",
            toX.map { String(Int($0)) } ?? "", toY.map { String(Int($0)) } ?? "",
            "\(deltaX),\(deltaY)", "\(milliseconds)"
        ].joined(separator: "|")
    }

    /// Maps this action onto an existing Morph tool call, or `nil` when the
    /// action must be handled directly by `NOCAExecutor` (`wait`, `done`) or
    /// is invalid for the target (e.g. coordinate click in the sandbox).
    public func toolCall() -> (toolName: String, arguments: [String: JSONValue])? {
        switch kind {
        case .observe:
            return target == .sandboxBrowser
                ? ("browser_read", [:])
                : ("inspect_ui_elements", [:])
        case .click:
            if target == .sandboxBrowser {
                guard let selector, !selector.isEmpty else { return nil }
                return ("browser_click", ["target": .string(selector)])
            }
            guard let x, let y else { return nil }
            return ("mouse_click", ["x": .double(x), "y": .double(y)])
        case .type:
            guard let text, !text.isEmpty else { return nil }
            if target == .sandboxBrowser {
                guard let selector, !selector.isEmpty else { return nil }
                return ("browser_type", ["selector": .string(selector), "text": .string(text)])
            }
            return ("type_text", ["text": .string(text)])
        case .key:
            guard let key, !key.isEmpty else { return nil }
            return target == .sandboxBrowser
                ? ("browser_press_key", ["key": .string(key)])
                : ("press_key", ["key": .string(key)])
        case .scroll:
            return target == .sandboxBrowser
                ? ("browser_scroll", ["delta_y": .int(deltaY)])
                : ("scroll", ["delta_x": .int(deltaX), "delta_y": .int(deltaY)])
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

    /// Mutating actions require verification afterwards (assessor step).
    public var isMutating: Bool {
        switch kind {
        case .click, .type, .key, .scroll, .drag: return true
        case .observe, .wait, .done: return false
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
    /// Parses one planner turn: `{"action":"click","target":"sandbox","selector":"#go"}`
    /// Desktop clicks use `"x"/"y"`; drags use `"x","y","to_x","to_y"`.
    public static func parse(_ raw: String) throws -> NOCAAction {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let actionName = (obj["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let kind = NOCAActionKind(rawValue: actionName) else {
            // Distinguish a recognisable-but-unknown action from malformed JSON.
            if let parsed = try? JSONSerialization.jsonObject(with: trimmed.data(using: .utf8) ?? Data()) as? [String: Any],
               let name = parsed["action"] as? String {
                throw NOCAParseError.unknownAction(name)
            }
            throw NOCAParseError.invalidJSON
        }

        let targetName = ((obj["target"] as? String) ?? "sandbox").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let target = NOCATarget(rawValue: targetName) else {
            throw NOCAParseError.invalidTarget(targetName)
        }

        func str(_ key: String) -> String? {
            guard let value = obj[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }
        func num(_ key: String) -> Double? {
            if let n = obj[key] as? NSNumber { return n.doubleValue }
            if let s = obj[key] as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return nil
        }
        func intValue(_ key: String, default def: Int) -> Int {
            if let n = obj[key] as? NSNumber { return n.intValue }
            if let s = obj[key] as? String, let v = Int(s) { return v }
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
        case .observe, .done:
            return NOCAAction(kind: kind, target: target, answer: str("answer"))
        case .click:
            if target == .sandboxBrowser {
                guard let selector = str("selector") ?? str("text") else { throw NOCAParseError.missingField("selector") }
                return NOCAAction(kind: kind, target: target, selector: selector)
            }
            return NOCAAction(kind: kind, target: target,
                              x: try coordinate("x", required: true),
                              y: try coordinate("y", required: true))
        case .type:
            guard let text = str("text") else { throw NOCAParseError.missingField("text") }
            return NOCAAction(kind: kind, target: target, selector: str("selector"), text: text)
        case .key:
            guard let key = str("key") else { throw NOCAParseError.missingField("key") }
            return NOCAAction(kind: kind, target: target, key: key)
        case .scroll:
            return NOCAAction(kind: kind, target: target,
                              x: try coordinate("x", required: false),
                              y: try coordinate("y", required: false),
                              deltaX: intValue("delta_x", default: 0),
                              deltaY: intValue("delta_y", default: 0))
        case .drag:
            return NOCAAction(kind: kind, target: target,
                              x: try coordinate("x", required: true),
                              y: try coordinate("y", required: true),
                              toX: try coordinate("to_x", required: true),
                              toY: try coordinate("to_y", required: true))
        case .wait:
            return NOCAAction(kind: kind, target: target,
                              milliseconds: max(0, min(intValue("milliseconds", default: 500), 30_000)))
        }
    }
}

// MARK: - Planner

public protocol NOCAPlanner: Sendable {
    func plan(goal: String, observation: String, history: [String]) async throws -> NOCAAction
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

/// OpenAI-compatible planner (Ollama `/v1`, NVIDIA NIM, or any compatible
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

    public func plan(goal: String, observation: String, history: [String]) async throws -> NOCAAction {
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NOCAPlannerError.emptyModel
        }
        var url = baseURL
        if !url.path().hasSuffix("/v1") {
            url.appendPathComponent("v1")
        }
        url.appendPathComponent("chat/completions")

        let system = """
        You are Morph's NOCA planner, a computer-use agent. Return EXACTLY ONE JSON object, nothing else.
        Shape: {"action":"observe|click|type|key|scroll|drag|wait|done","target":"sandbox|desktop", ...}
        - Prefer target "sandbox" (Morph's isolated mini-computer browser) for web tasks. Use "desktop" only when the goal needs the user's visible desktop.
        - Sandbox: click/type use "selector" (CSS selector or visible text); key uses "key"; scroll uses "delta_y".
        - Desktop: click/drag use "x","y" (and "to_x","to_y" for drag) from the last observation; type uses "text"; key uses "key".
        - Observe first when you do not know the current UI. Use "done" with "answer" only when the goal is complete.
        Never invent coordinates or selectors that were not in the observation.
        """
        let user = """
        Goal: \(goal)
        Recent actions:
        \(history.isEmpty ? "(none)" : history.joined(separator: "\n"))
        Latest observation:
        \(observation.isEmpty ? "(no observation yet — observe first)" : observation)
        """
        let body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user]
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

/// Planner backed by the local Muse model (Magnitude, Anthropic-compatible
/// Messages API). Used when no OpenAI-compatible planner model is configured,
/// so NOCA plans with the same local model Morph itself runs on.
public struct AnthropicMessagesPlanner: NOCAPlanner {
    public let backend: MagnitudeClaudeBackend

    public init(backend: MagnitudeClaudeBackend = MagnitudeClaudeBackend()) {
        self.backend = backend
    }

    public func plan(goal: String, observation: String, history: [String]) async throws -> NOCAAction {
        guard let model = backend.defaultModel, !model.isEmpty else {
            throw NOCAPlannerError.emptyModel
        }
        // Reuse the backend's request/response conversion by driving its chat
        // with the JSON-action prompt; the transport override is only for
        // tests, where the backend itself is built with a stub transport.
        let system = """
        You are Morph's NOCA planner, a computer-use agent. Return EXACTLY ONE JSON object, nothing else.
        Shape: {"action":"observe|click|type|key|scroll|drag|wait|done","target":"sandbox|desktop", ...}
        Prefer target "sandbox" (Morph's isolated mini-computer browser) for web tasks. Use "desktop" only when the goal needs the user's visible desktop.
        Sandbox: click/type use "selector"; key uses "key"; scroll uses "delta_y". Desktop: click/drag use "x","y" (and "to_x","to_y" for drag); type uses "text".
        Observe first when you do not know the current UI. Use "done" with "answer" only when the goal is complete.
        Never invent coordinates or selectors that were not in the observation.
        """
        let user = """
        Goal: \(goal)
        Recent actions:
        \(history.isEmpty ? "(none)" : history.joined(separator: "\n"))
        Latest observation:
        \(observation.isEmpty ? "(no observation yet — observe first)" : observation)
        """
        let response = try await backend.chat(
            model: model,
            messages: [
                OllamaChatMessage(role: "system", content: system),
                OllamaChatMessage(role: "user", content: user)
            ],
            tools: nil,
            think: false
        )
        let content = response.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { throw NOCAParseError.invalidJSON }
        return try NOCAActionParser.parse(content)
    }
}

/// Resolves the NOCA planner for the current configuration: an explicit
/// OpenAI-compatible model wins; otherwise the local Claude (Magnitude)
/// model is used, then a user-run external NOCA bridge.
public enum NOCAPlannerFactory {
    public static func makePlanner(config: NOCAConfig) -> (any NOCAPlanner)? {
        if !config.plannerModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let baseURL = config.baseURL {
            return OpenAICompatiblePlanner(baseURL: baseURL, model: config.plannerModel)
        }
        if MagnitudeClaudeBackend.environmentModel != nil {
            return AnthropicMessagesPlanner()
        }
        return nil
    }
}

/// Lite mode (mirrors NOCA's model-free controller): a caller-supplied
/// structured request maps directly to an action without any model call.
public enum NOCALite {
    public static func action(kind: String, target: String = "sandbox", fields: [String: String]) throws -> NOCAAction {
        var obj: [String: Any] = ["action": kind, "target": target]
        for (key, value) in fields {
            if let n = Double(value), key != "selector" && key != "text" && key != "key" && key != "answer" {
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
            return "NOCA desktop actions are disabled. Enable user-desktop control (or use the sandbox target)."
        case .noToolMapping(let action):
            return "No executor mapping for NOCA action \(action.kind.rawValue) on \(action.target.rawValue)."
        }
    }
}

public struct NOCAEngine: Sendable {
    public let planner: any NOCAPlanner
    public let allowUserDesktop: Bool
    public let repeatLimit: Int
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

    public func nextAction(goal: String, observation: String, history: [String]) async throws -> NOCAAction {
        try await planner.plan(goal: goal, observation: observation, history: history)
    }
}

/// Executes a validated NOCA action through Morph's existing tools. Desktop
/// actions are refused unless `allowUserDesktop` is true; sandbox actions
/// always stay inside `MorphSandboxBrowser`.
public enum NOCAExecutor {
    public static func execute(
        _ action: NOCAAction,
        allowUserDesktop: Bool,
        brainStore: SecondBrainStore = .shared
    ) async -> AgentToolResult {
        // Virtual-computer only by default: refuse *every* desktop
        // action (including observe, which would inspect the real UI)
        // unless the user explicitly enabled user-desktop control.
        if action.target == .desktop && !allowUserDesktop {
            return AgentToolResult(success: false, output: NOCAEngineError.desktopDisabled.localizedDescription)
        }
        switch action.kind {
        case .done:
            return AgentToolResult(success: true, output: action.answer ?? "Completed.")
        case .wait:
            try? await Task.sleep(nanoseconds: UInt64(max(0, action.milliseconds)) * 1_000_000)
            return AgentToolResult(success: true, output: "Waited \(action.milliseconds)ms.")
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
    /// On by default: Morph runs as a NOCA-style planner→executor agent.
    /// Sandbox-first is the default posture — `allowUserDesktop` stays off
    /// and desktop actions stay approval-gated until the user opts in.
    public var enabled: Bool = true
    /// OpenAI-compatible base URL (e.g. `http://localhost:11434/v1` or an
    /// NVIDIA NIM endpoint). Ollama's `/v1` is the zero-key default.
    public var baseURLString: String = "http://localhost:11434/v1"
    public var plannerModel: String = ""
    public var executorModel: String = ""
    public var allowUserDesktop: Bool = false
    public var requireApprovalForDesktopActions: Bool = true
    /// Optional URL of a user-run NVIDIA NOCA service (Go CLI + Python agent)
    /// on a supported target. Empty = local planner only.
    public var externalBridgeURLString: String = ""

    public init() {}

    public var baseURL: URL? { URL(string: baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)) }
    public var externalBridgeURL: URL? {
        let value = externalBridgeURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : URL(string: value)
    }
}

// Not @MainActor: `AgentRunner`'s Sendable tool-definitions provider reads
// `config.enabled` from a non-isolated context. A lock guards the stored
// value; @Published updates still originate from the main-actor UI.
public final class NOCAStore: ObservableObject, @unchecked Sendable {
    public static let shared = NOCAStore()

    @Published public private(set) var config: NOCAConfig

    private static let defaultsKey = "com.morph.noca.config"
    private let lock = NSLock()

    public init(config: NOCAConfig? = nil) {
        if let config {
            self.config = config
        } else if !MorphEnvironment.isTestingEnvironment,
                  let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
                  let decoded = try? JSONDecoder().decode(NOCAConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = NOCAConfig()
        }
    }

    public var isEnabled: Bool {
        lock.lock(); defer { lock.unlock() }
        return config.enabled
    }

    public func update(_ mutate: (inout NOCAConfig) -> Void) {
        lock.lock()
        var next = config
        mutate(&next)
        config = next
        lock.unlock()
        guard !MorphEnvironment.isTestingEnvironment,
              let data = try? JSONEncoder().encode(next) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }
}

// NOCAConfig needs Codable for persistence; keep the conformance here so the
// struct stays easy to read above.
extension NOCAConfig: Codable {}
