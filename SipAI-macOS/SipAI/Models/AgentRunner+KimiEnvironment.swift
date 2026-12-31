import Foundation

extension AgentRunner {
    /// What a kimi child runs with: `buildEnvironment`, and the variables
    /// kimi's own config says hold a provider's key (`api_key_env`), from
    /// the login shell a terminal user exports them in — a GUI app has
    /// launchd's environment, without them, and kimi then refuses every
    /// turn. Kimi's children alone: the same variable can be another tool's
    /// key (`ANTHROPIC_API_KEY`), and handed to that tool it would move it
    /// from its plan to paying by the key.
    ///
    /// Callers await `ShellEnvironment.prepare()` first, as for
    /// `buildEnvironment`.
    nonisolated static func kimiEnvironment() -> [String: String] {
        var environment = buildEnvironment()
        let config = (try? Data(contentsOf: KimiSessionScanner.configFile)).map { String(decoding: $0, as: UTF8.self) }
        for name in KimiConfigProviders.read(config ?? "").keyVariables where environment[name]?.isEmpty ?? true {
            environment[name] = ShellEnvironment.resolve(name)
        }
        return environment
    }
}
