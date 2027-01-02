import Foundation

public enum PStackPlaybookKind: String, Sendable, Equatable, CaseIterable {
    case bugFix = "bug_fix"
    case feature = "feature"
    case refactoring = "refactoring"
    case investigation = "investigation"
    case autonomousRun = "autonomous_run"
    case directAnswer = "direct_answer"

    public var title: String {
        switch self {
        case .bugFix: return "Bug Fix"
        case .feature: return "Feature"
        case .refactoring: return "Refactoring"
        case .investigation: return "Investigation"
        case .autonomousRun: return "Autonomous Run"
        case .directAnswer: return "Direct Answer"
        }
    }

    public var steps: [String] {
        switch self {
        case .bugFix:
            return [
                "Reproduce symptom and isolate root cause",
                "Apply minimal fix at root cause",
                "Verify fix with observed runtime check"
            ]
        case .feature:
            return [
                "Name data shape and boundary contract",
                "Implement in verifiable units",
                "Verify behavior with observed output"
            ]
        case .refactoring:
            return [
                "Subtract dead code and redundant layers",
                "Apply behavior-preserving reshape",
                "Verify existing behavior stays green"
            ]
        case .investigation:
            return [
                "Inspect relevant files or live state",
                "Cite observed facts and mark inferences"
            ]
        case .autonomousRun:
            return [
                "Break goal into verifiable steps",
                "Execute and verify each mutation",
                "Summarize observed results concisely"
            ]
        case .directAnswer:
            return [
                "Answer directly with verified facts"
            ]
        }
    }

    public var compactDirective: String {
        switch self {
        case .bugFix:
            return "[P-Stack Playbook: Bug Fix — repro first, fix root cause (not symptom), verify with observed check]"
        case .feature:
            return "[P-Stack Playbook: Feature — name data shape first, build minimal unit, verify behavior]"
        case .refactoring:
            return "[P-Stack Playbook: Refactoring — subtract dead weight first, preserve behavior, verify]"
        case .investigation:
            return "[P-Stack Playbook: Investigation — read-only inspection, cite observed evidence only]"
        case .autonomousRun:
            return "[P-Stack Playbook: Autonomous Run — sequence verifiable units, guard context, prove every mutation]"
        case .directAnswer:
            return "[P-Stack Playbook: Direct Answer — concise, unslopped, literal]"
        }
    }

    public var initialPlanSteps: [AgentPlanStep] {
        steps.enumerated().map { index, step in
            AgentPlanStep(title: step, status: index == 0 ? .running : .pendingApproval)
        }
    }
}

public enum PStackPlaybookRouter: Sendable {
    private static let bugKeywords = ["fix", "bug", "error", "crash", "broken", "fail", "failing", "issue", "drift", "stuck"]
    private static let refactorKeywords = ["refactor", "clean up", "cleanup", "simplify", "deduplicate", "remove dead", "subtract"]
    private static let investigationKeywords = ["how does", "why does", "why is", "explain", "inspect", "check", "find out"]
    private static let featureKeywords = ["build", "create", "add", "implement", "write", "make", "generate"]

    public static func route(goal: String, executionMode: TaskExecutionMode) -> PStackPlaybookKind {
        let lower = goal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return .directAnswer }

        if containsWord(in: lower, from: bugKeywords) {
            return .bugFix
        }
        if containsWord(in: lower, from: refactorKeywords) {
            return .refactoring
        }
        if containsWord(in: lower, from: featureKeywords) {
            return .feature
        }
        if executionMode == .virtualComputer || executionMode == .backgroundVirtualComputer {
            return containsWord(in: lower, from: investigationKeywords) ? .investigation : .autonomousRun
        }
        if containsWord(in: lower, from: investigationKeywords) {
            return .investigation
        }
        return .directAnswer
    }

    private static func containsWord(in text: String, from keywords: [String]) -> Bool {
        keywords.contains { keyword in
            if keyword.contains(" ") {
                return text.contains(keyword)
            }
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: keyword))\\b"
            return text.range(of: pattern, options: .regularExpression) != nil
        }
    }
}

public enum PStackContextGuard: Sendable {
    public static let defaultToolOutputMaxChars = 2400

    public static func compactToolOutput(_ output: String, maxChars: Int = defaultToolOutputMaxChars) -> String {
        guard maxChars > 200, output.count > maxChars else {
            return output
        }
        let headChars = maxChars / 2
        let tailChars = maxChars - headChars - 64
        guard headChars > 0, tailChars > 0 else {
            return String(output.prefix(maxChars))
        }
        let omitted = output.count - headChars - tailChars
        let head = output.prefix(headChars)
        let tail = output.suffix(tailChars)
        return "\(head)\n[... P-Stack Context Guard: omitted \(omitted) chars ...]\n\(tail)"
    }
}

public enum PStackBoundaryValidator: Sendable {
    public static func validateToolCall(
        name: String,
        arguments: [String: JSONValue],
        workspaceRoot: URL? = nil,
        baseDirectory: URL? = nil
    ) -> String? {
        switch name {
        case "run_shell", "noca_terminal":
            if stringArg("command", in: arguments).isEmpty {
                return "Boundary error: `\(name)` requires a non-empty `command` string."
            }
        case "noca_file_read", "noca_file_write":
            let path = stringArg("path", in: arguments)
            if path.isEmpty {
                return "Boundary error: `\(name)` requires a non-empty `path` string."
            }
            if let workspaceRoot {
                if path.contains("\0") {
                    return "Boundary error: `\(name)` path must not contain null bytes."
                }
                if resolveSafePath(path, within: workspaceRoot, baseDirectory: baseDirectory) == nil {
                    return "Boundary error: `\(name)` path escapes workspace root."
                }
            } else if containsTraversalOrNull(path) {
                return "Boundary error: `\(name)` path must not contain `..` traversal or null bytes."
            }
        case "noca_open", "browser_open":
            if stringArg("url", in: arguments).isEmpty {
                return "Boundary error: `\(name)` requires a non-empty `url` string."
            }
        default:
            break
        }
        return nil
    }

    public static func resolveSafePath(
        _ rawPath: String,
        within rootDirectory: URL,
        baseDirectory: URL? = nil
    ) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }

        let fileSystemRoot = URL(fileURLWithPath: "/")
        guard let canonicalRoot = resolveRealPath(rootDirectory.path, from: fileSystemRoot) else {
            return nil
        }
        let rootPath = canonicalRoot.path
        let rootPrefix = rootPath == "/" ? "/" : rootPath + "/"

        let base: URL
        if let baseDirectory {
            guard let resolvedBase = resolveRealPath(baseDirectory.path, from: fileSystemRoot) else {
                return nil
            }
            base = resolvedBase
        } else {
            base = canonicalRoot
        }

        let start = trimmed.hasPrefix("/") ? fileSystemRoot : base
        guard let canonicalCandidate = resolveRealPath(trimmed, from: start) else {
            return nil
        }
        let candidatePath = canonicalCandidate.path
        guard candidatePath == rootPath || candidatePath.hasPrefix(rootPrefix) else {
            return nil
        }
        return canonicalCandidate
    }

    private static let maxSymlinkDepth = 16

    private static func resolveRealPath(_ path: String, from base: URL, depth: Int = 0) -> URL? {
        var current = base
        for componentSubstring in path.split(separator: "/") {
            let component = String(componentSubstring)
            if component.isEmpty || component == "." {
                continue
            }
            if component == ".." {
                if current.path != "/" {
                    current = current.deletingLastPathComponent()
                }
                continue
            }

            let next = current.appendingPathComponent(component)
            var st = stat()
            if lstat(next.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                guard depth < maxSymlinkDepth,
                      let target = try? FileManager.default.destinationOfSymbolicLink(atPath: next.path) else {
                    return nil
                }
                let linkBase = target.hasPrefix("/") ? URL(fileURLWithPath: "/") : current
                guard let resolvedTarget = resolveRealPath(target, from: linkBase, depth: depth + 1) else {
                    return nil
                }
                current = resolvedTarget
            } else {
                current = next
            }
        }
        return current
    }

    private static func containsTraversalOrNull(_ path: String) -> Bool {
        if path.contains("\0") {
            return true
        }
        return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
    }

    private static func stringArg(_ key: String, in arguments: [String: JSONValue]) -> String {
        guard case let .string(value)? = arguments[key] else { return "" }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
