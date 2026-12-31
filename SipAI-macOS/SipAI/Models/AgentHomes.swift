// AgentHomes.swift
// SipAI macOS — the folders an agent's command-line tool keeps a sign-in in.
//
// Claude Code and Codex keep ONE login per folder: Claude Code its
// `.claude.json` and a Keychain item named after the folder, Codex its
// `auth.json`. Another account lives in a folder of its own NEXT TO the
// tool's own — `~/.claude-2`, `~/.codex-2` — named through the tool's own
// variable (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`), so the tool's own terminal
// reaches it the same way (`CODEX_HOME=~/.codex-2 codex`). With its variable
// set, claude keeps everything inside that folder (`.claude.json`,
// `projects/`, `sessions/`, `plugins/`), and the tool's own folder is left
// alone; codex keeps its `auth.json`, `sessions/` and writer locks there.
//
// Every rule here is pure, so `Verification/AgentHomes/run.sh` compiles
// this file against a driver.

import Foundation

/// One folder an agent's tool keeps a sign-in in.
struct AgentHome: Hashable, Identifiable {
    let agentKey: String
    /// 1: the tool's own folder; 2, 3, …: the folders SipAI made beside it.
    let index: Int

    var id: String { "\(agentKey)@\(index)" }

    /// The tool's own folder.
    nonisolated static func own(_ agentKey: String) -> AgentHome {
        AgentHome(agentKey: agentKey, index: 1)
    }

    nonisolated var isOwn: Bool { index <= 1 }

    /// The tool's variable naming its folder; nil for an agent SipAI makes
    /// no second folder for (Kimi Code keeps its accounts side by side in
    /// one; the Antigravity CLI has no such variable).
    nonisolated static func variable(agentKey: String) -> String? {
        switch agentKey {
        case "claude_code": return "CLAUDE_CONFIG_DIR"
        case "codex": return "CODEX_HOME"
        default: return nil
        }
    }

    /// The tool's own folder's name in the home directory.
    nonisolated static func baseName(agentKey: String) -> String? {
        switch agentKey {
        case "claude_code": return ".claude"
        case "codex": return ".codex"
        default: return nil
        }
    }

    /// Whether SipAI can give this agent another folder.
    nonisolated static func takesFolders(agentKey: String) -> Bool {
        variable(agentKey: agentKey) != nil
    }

    /// The folder. The tool's own: what its variable names in SipAI's own
    /// environment, else its default. Another: `~/<base>-<index>`.
    nonisolated func folder(
        homeDirectory: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard let base = Self.baseName(agentKey: agentKey) else { return nil }
        if isOwn {
            if let name = Self.variable(agentKey: agentKey),
               let set = environment[name]?.trimmingCharacters(in: .whitespaces), !set.isEmpty {
                return URL(fileURLWithPath: (set as NSString).expandingTildeInPath, isDirectory: true)
            }
            return URL(fileURLWithPath: homeDirectory, isDirectory: true)
                .appendingPathComponent(base, isDirectory: true)
        }
        return URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("\(base)-\(index)", isDirectory: true)
    }

    /// What a child of this account is started with: the tool's variable
    /// naming its folder. Nothing for the tool's own folder — the child
    /// takes whatever SipAI's environment says, as it always has.
    nonisolated func environment(homeDirectory: String = NSHomeDirectory()) -> [String: String] {
        guard !isOwn, let name = Self.variable(agentKey: agentKey),
              let folder = folder(homeDirectory: homeDirectory) else { return [:] }
        return [name: folder.path]
    }

    /// The account a file of the tool's belongs to: the folder SipAI made
    /// that holds it (`~/.codex-2/sessions/…` is the second), else the
    /// tool's own. Read off the path alone, so a runner made for a
    /// session's transcript knows its account with nothing else passed in.
    nonisolated static func index(ofPath path: String, agentKey: String,
                                  homeDirectory: String = NSHomeDirectory()) -> Int {
        guard let base = baseName(agentKey: agentKey) else { return 1 }
        // Both as the file system standardizes them: a folder listing hands
        // back `/private/var/…` for a home given as `/var/…`.
        let home = (homeDirectory as NSString).standardizingPath
        let path = (path as NSString).standardizingPath
        let prefix = (home as NSString).appendingPathComponent(base) + "-"
        guard path.hasPrefix(prefix) else { return 1 }
        let rest = path.dropFirst(prefix.count)
        let digits = rest.prefix { ("0"..."9").contains($0) }
        guard !digits.isEmpty, let n = Int(digits), n >= 2,
              rest.dropFirst(digits.count).first.map({ $0 == "/" }) ?? true else { return 1 }
        return n
    }

    /// The folder a new session starts in. `picked` is the Account chip's
    /// pick, the agent's last, or a scheduled task's own; a folder SipAI no
    /// longer records is the tool's own. A folder known to be signed out
    /// gives way to the first one signed in — for a session the user
    /// starts, whose chip then names that one. A scheduled run keeps the
    /// account its task names (`keepsPick`): run on another, it would be
    /// billed there with nothing on screen saying so; signed out, it fails
    /// in the tool's own words.
    nonisolated static func startIndex(
        picked: Int, recorded: [Int], keepsPick: Bool, signedOut: Set<Int>, firstSignedIn: Int?
    ) -> Int {
        let index = picked >= 2 && recorded.contains(picked) ? picked : 1
        guard !keepsPick, signedOut.contains(index) else { return index }
        return firstSignedIn ?? index
    }

    /// The folder another account is given: the lowest index from 2 that no
    /// account of the agent holds yet.
    nonisolated static func nextIndex(after taken: [Int]) -> Int {
        var n = 2
        while taken.contains(n) { n += 1 }
        return n
    }

    // MARK: What each tool keeps in its folder

    /// Claude Code's transcripts (`projects/`).
    nonisolated var claudeProjects: URL? {
        folder()?.appendingPathComponent("projects", isDirectory: true)
    }

    /// Claude Code's heartbeats (`sessions/<pid>.json`).
    nonisolated var claudeHeartbeats: URL? {
        folder()?.appendingPathComponent("sessions", isDirectory: true)
    }

    /// Claude Code's state file: `~/.claude.json` BESIDE its own folder when
    /// no variable names one, INSIDE a folder its variable names (measured).
    nonisolated func claudeStateFile(
        homeDirectory: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard agentKey == "claude_code" else { return nil }
        let named = environment["CLAUDE_CONFIG_DIR"].map { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? false
        if isOwn && !named {
            return URL(fileURLWithPath: homeDirectory, isDirectory: true).appendingPathComponent(".claude.json")
        }
        return folder(homeDirectory: homeDirectory, environment: environment)?
            .appendingPathComponent(".claude.json")
    }

    /// Codex's rollouts (`sessions/`).
    nonisolated var codexSessions: URL? {
        folder()?.appendingPathComponent("sessions", isDirectory: true)
    }
}

/// The folders SipAI made for an agent's other accounts, as its config
/// records them (`agent_account_homes`), readable off the main actor by the
/// scanners and the heartbeat store. `ConfigManager` writes it whenever the
/// record changes, and at launch.
enum AgentHomes {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded: [String: [Int]] = [:]

    static func set(_ map: [String: [Int]]) {
        lock.lock(); recorded = map; lock.unlock()
    }

    /// The agent's other folders, in index order.
    nonisolated static func extra(_ agentKey: String) -> [AgentHome] {
        lock.lock(); defer { lock.unlock() }
        return (recorded[agentKey] ?? []).filter { $0 >= 2 }.sorted()
            .map { AgentHome(agentKey: agentKey, index: $0) }
    }

    /// The tool's own folder, then its other ones.
    nonisolated static func all(_ agentKey: String) -> [AgentHome] {
        [AgentHome.own(agentKey)] + extra(agentKey)
    }
}
