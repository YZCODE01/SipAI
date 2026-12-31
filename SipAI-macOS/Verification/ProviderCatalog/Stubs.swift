// Stand-ins for the app types ConfigManager references, so the REAL
// ConfigManager.swift and ProviderCatalog.swift can be compiled and
// exercised outside the app target.
//
// Only the shape matters here — none of these is under test. The two
// files that ARE under test are compiled verbatim from SipAI/Models/.
//
// `SipaiPaths` is redirected into a throwaway directory: this harness
// must never read or write the real
// ~/Library/Application Support/SipAI/config.json.

import Foundation

enum SipaiPaths {
    /// Set by main.swift before anything touches config.
    nonisolated(unsafe) static var dataDir: URL =
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sipai-provider-harness")

    static var configFile: URL { dataDir.appendingPathComponent("config.json") }
    static var generalSystemPromptFile: URL { dataDir.appendingPathComponent("system_prompt.md") }

    static func ensureDataDir() {
        try? FileManager.default.createDirectory(at: dataDir,
                                                 withIntermediateDirectories: true)
    }
}

enum ShellEnvironment {
    /// The harness never wants a real shell export to decide a test.
    static func resolve(_ name: String) -> String? { nil }
}

/// ConfigManager holds a Kimi skill pick to one skill — the real rule,
/// from SkillModel.swift.
enum SkillAgent {
    static func oneSkillPerMessage(_ agent: String) -> Bool { agent == "kimi" }
}

enum AppTheme: String { case system, light, dark }
enum AppLanguage: String {
    case english = "en"
    static var effective: AppLanguage { .english }
    var localizationCode: String { rawValue }
}
enum FontTier: String { case compact, standard, large }
enum AgentGroupMode: String { case none, folder, task }

struct AgentLaunchOptions: Equatable {
    var permissionMode: String? = nil
    var planAsksUser: Bool = false
    var model: String? = nil
    var effort: String? = nil
    var effortBeforePersistent: String? = nil
    var modelFullId: String? = nil
    var fastMode: Bool = false
    var serviceTier: String? = nil
    var chatOnly: Bool = false
    var nonStop: Bool = false
}

enum AgentAskingMode {
    static func normalized(_ mode: String?) -> String? {
        guard let mode, !mode.isEmpty, mode != "codex-agent", mode != "kimi-manual" else { return nil }
        return mode
    }
}

enum ClaudeModelDisplay {
    static func name(for id: String) -> String { id }
    static func splitVariant(_ id: String) -> (base: String, variant: String) {
        (id, "")
    }
    static func isNewer(_ a: String, than b: String) -> Bool { false }
    /// The observed-id pool needs a family and a version to file an
    /// id; answering "none" keeps the pool empty here, which is fine —
    /// this harness is about providers.
    static func parts(of id: String) -> (family: String?, digits: [Int]) { (nil, []) }
    static func familyAlias(of id: String) -> String? { nil }
    static func isFullId(_ value: String) -> Bool { false }
    /// The real one refuses a pairing whose family contradicts its
    /// alias — see Verification/ComposerModelChip, which exercises it.
    /// Permissive here: this harness is about providers.
    static func canResolve(alias: String, to fullId: String) -> Bool { true }
}

/// `ConfigManager.resolvedModel` / `rememberedModelName` read the
/// installed claude's alias table through this. Knows nothing here:
/// every alias falls to whatever the config observed, and an id is
/// named as itself. Verification/ComposerModelChip exercises the real
/// one.
enum ClaudeModelCatalog {
    enum AliasSource { case environment, binary, observed }
    struct Resolution: Equatable {
        let id: String
        let source: AliasSource
    }
    static func resolvedModel(alias: String,
                              observed: (String) -> String?) -> Resolution? {
        observed(alias).map { Resolution(id: $0, source: .observed) }
    }
    static func displayName(forId id: String) -> String { id }
    static func family(ofId id: String) -> String? { ClaudeModelDisplay.familyAlias(of: id) }
}
