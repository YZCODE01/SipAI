// Stand-ins for the app types the readers under test touch, so the
// harness compiles the REAL scanners and parsers rather than a
// paraphrase of them. Only the members they call exist, and each
// answers "no signal" — none of them is what this harness measures.
//
// Nothing here is part of the app target.
import Foundation

enum AgentSessionTailer {
    static let terminatingStopReasons: Set<String> = []
    static func progressState(forRawRecord obj: [String: Any]) -> Bool? { nil }
}

struct ScheduledTaskDefinition: Equatable {
    var name: String
    var description: String
    var workingDirectory: URL? = nil
    var agent: String = "claude_code"
    static func read(name: String, skillFile: URL) -> ScheduledTaskDefinition? { nil }
}

enum ClaudeSessionStatusStore {
    enum Verdict { case busy, idle, unknown }
    static func verdict(sessionId: String) -> Verdict { .unknown }
}

/// The runner is not compiled here; the readers only need the event
/// shapes and the one string the interrupted marker uses.
struct StreamEvent {
    /// The claude record the event was drawn from (the real one's
    /// `recordUuid`), which the parser stamps on a record's events.
    var recordUuid: String? = nil
    /// The real one marks a `!` command's row; the readers pass it.
    var shellCommand: Bool = false
    let kind: StreamEventKind
    let contextTokens: Int?
    let isSystemNotice: Bool
    let sentIntoTurn: Bool
    /// And whether a user-column row is part of the agent's answer, which
    /// the readers and the tailer hand through.
    var belongsToAnswer: Bool = false
    let fastModeState: String?
    let fastModeDisabledReason: String?
    let callSpeed: String?
    let modelContextWindows: [String: Int]?
    let turnFailure: String?
    let refusedAsTooLong: Bool
    let attachedFiles: [String]

    init(kind: StreamEventKind, contextTokens: Int? = nil,
         isSystemNotice: Bool = false, sentIntoTurn: Bool = false, belongsToAnswer: Bool = false,
         fastModeState: String? = nil,
         fastModeDisabledReason: String? = nil, callSpeed: String? = nil,
         modelContextWindows: [String: Int]? = nil,
         turnFailure: String? = nil,
         refusedAsTooLong: Bool = false,
         attachedFiles: [String] = [],
         shellCommand: Bool = false) {
        self.shellCommand = shellCommand
        self.kind = kind
        self.contextTokens = contextTokens
        self.isSystemNotice = isSystemNotice
        self.sentIntoTurn = sentIntoTurn
        self.belongsToAnswer = belongsToAnswer
        self.fastModeState = fastModeState
        self.fastModeDisabledReason = fastModeDisabledReason
        self.callSpeed = callSpeed
        self.modelContextWindows = modelContextWindows
        self.turnFailure = turnFailure
        self.refusedAsTooLong = refusedAsTooLong
        self.attachedFiles = attachedFiles
    }
}

enum StreamEventKind {
    case userMessage(text: String)
    case assistantText(text: String)
    case thinking(text: String)
    case toolUse(toolUseId: String, name: String, input: [String: Any])
    case toolResult(toolUseId: String, output: String, isError: Bool)
    case systemInit(sessionId: String, model: String, cwd: String)
    case result(durationMs: Int, totalCostUSD: Double?, numTurns: Int,
                inputTokens: Int, outputTokens: Int)
    case compaction(preTokens: Int?, postTokens: Int?)
    case shellOutput(ShellCommandOutput)
    case error(message: String)
    case interrupted(message: String)
}

enum AgentRunner {
    static let interruptedByUserMessage = "Interrupted"
}

// --- App-level neighbours of ConfigManager / AgentLaunchOptions ---
//
// The window rules under test live beside the model catalogs, so those
// two files are compiled in for real. These are the types they touch
// and this harness does not measure.
//
// `SipaiPaths` is redirected into a throwaway directory: this harness
// must never read or write the real
// ~/Library/Application Support/SipAI/config.json.

enum SipaiPaths {
    nonisolated(unsafe) static var dataDir: URL =
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sipai-claudemodelswitch-harness")

    static var configFile: URL { dataDir.appendingPathComponent("config.json") }
    static var generalSystemPromptFile: URL {
        dataDir.appendingPathComponent("system_prompt.md")
    }

    static func ensureDataDir() {
        try? FileManager.default.createDirectory(at: dataDir,
                                                 withIntermediateDirectories: true)
    }
}

enum ShellEnvironment {
    static func resolve(_ name: String) -> String? { nil }
    static func resolveIfCaptured(_ name: String) -> String? { nil }
}

enum AppTheme: String { case system, light, dark }
enum AppLanguage: String {
    case english = "en"
    static var effective: AppLanguage { .english }
    var localizationCode: String { rawValue }
}
enum FontTier: String { case compact, standard, large }
enum AgentGroupMode: String { case none, folder, task }

/// Nothing here starts a process; the binary-table pass hands its path
/// to `ClaudeModelCatalog` directly.
enum AgentManager {
    nonisolated static func binaryPath(for key: String) -> String? { nil }
}


/// The app-server refresh `CodexCatalog.refreshFromCodex` runs — a
/// process spawn, which no harness performs. `binaryPath` answers nil
/// here anyway, so the catalog never reaches it.
enum CodexModelListRefresh {
    static func run(binary: String) async -> Bool { false }
    static func answer(binary: String) async -> [String: Any]? { nil }
}

/// The config write `CodexCatalog.setContextWindow` runs — also a
/// process spawn, also unreachable here since `binaryPath` is nil.
enum CodexConfigWrite {
    enum Outcome: Equatable {
        case written(version: String?, filePath: String?, overriddenBy: String?)
        case refused(code: String?, message: String)
        case unavailable
    }
    static func run(binary: String, keyPath: String, value: Int?) async -> Outcome {
        .unavailable
    }
}

/// The folder read `CodexCatalog.refreshSpeedSettings` sends — a spawn
/// as well, and unreachable for the same reason. The request builder
/// and the answers' parse are the real ones, in AgentLaunchOptions.swift.
extension CodexConfigRead {
    static func run(binary: String, cwd: String) async
    -> (config: [String: Any]?, requirements: [String: Any]?) { (nil, nil) }
}

extension StreamEvent {
    /// The real one's copy of an event onto the claude record it came from.
    init(copying event: StreamEvent, recordUuid: String?) {
        self = event
        self.recordUuid = recordUuid
    }
}
