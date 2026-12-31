// AntigravityChatOnly.swift
// Chat only for the Antigravity CLI (`agy`): a message whose turn has every
// tool but web search switched off.
//
// agy has no switch for it. Its modes decide only how much it asks before it
// acts; its permission rules are the user's, the same for every message (and
// an older agy did not apply them over `agy acp`, the route every SipAI turn
// takes); and an agent with fewer tools belongs to a conversation for good,
// from its first message.
// What agy does apply over `agy acp` is a hook — a `PreToolUse` handler in a
// plugin — run by the agy process, with that process's environment. So
// SipAI adds a plugin of its own to agy's configuration, once the user has
// said so: its hook refuses every tool call but `search_web` while
// `SIPAI_AGY_CHAT_ONLY=1` is in agy's environment, and lets every call
// through otherwise. Only a Chat only turn's `agy acp` gets the variable;
// every other agy — SipAI's other turns, agy's own terminal — runs as though
// the plugin were not there.
//
// Hazards, each of which fails quietly:
// * A plugin turned off in agy (its `/plugins`, `agy plugin disable`) runs
//   no hook, and a Chat only turn would run with every tool. agy records it
//   in its own `config.json` (`plugins.<name>.enabled`), which is read
//   before every Chat only message.
// * agy loads nothing from a plugin folder without its `plugin.json`, so
//   the manifest is written last.
// * A hook that FAILS — exits with an error, outlives its timeout, prints
//   no decision agy can read — lets the tool call THROUGH (an older agy
//   blocked the call, in every agy session on the Mac). So the
//   command prints its decision itself and exits 0 whatever `plutil`
//   answers: on a Chat only message a name it cannot read is not web
//   search, and is refused — with no `cat` to read the call, every call is.
//   It uses nothing but the shell, `cat` and `/usr/bin/plutil`, and always
//   reads its input to the end; what can still get a call past it — no
//   shell, its timeout — is what the driver's stop below is for.
// * The tool's name is read off agy's JSON with `plutil`, never looked for
//   in the text: a call's arguments can hold any words, a tool's name among
//   them.
// * agy knows a plugin by the NAME in its manifest, and a plugin of the
//   session's workspace (`.agents/plugins` and its three other spellings,
//   at every folder up to the repository's root) replaces the user's own of
//   that name: a folder that carries one named like SipAI's runs ITS hook,
//   and every tool with it. Such a folder is looked for before the turn,
//   which is then not sent.
// * Whatever lets a call past the hook — that, or an agy that reads hooks
//   another way — shows in what agy says of the turn: a tool other than web
//   search reported as run, or asked permission for. The driver stops the
//   turn there (`toolThatRan`, `toolAskedFor`).
//
// The rules are Foundation only, so the harness compiles them on their own;
// `AntigravityChatOnlyPlugin` is the MainActor copy the composer observes.

import Foundation

enum AntigravityChatOnly {
    /// The plugin's name: its folder's, and the one agy lists it under.
    static let pluginName = "sipai-chat-only"
    /// Set to "1" in a Chat only turn's `agy acp`, and nowhere else.
    static let variable = "SIPAI_AGY_CHAT_ONLY"
    /// The one tool a Chat only turn keeps: agy's web search.
    static let keptTool = "search_web"
    /// What the model is told when a call is refused.
    static let refusal = "Chat only is on for this message: SipAI has switched off every tool but web search. "
        + "Answer from the conversation and the web."

    static var configFolder: URL {
        AntigravityStore.home.appendingPathComponent(".gemini/config", isDirectory: true)
    }
    static var pluginFolder: URL {
        configFolder.appendingPathComponent("plugins/" + pluginName, isDirectory: true)
    }
    /// agy's own record of the plugins it has turned off.
    static var agyConfigFile: URL { configFolder.appendingPathComponent("config.json") }

    /// The environment a turn's `agy acp` gets on top of every agent's.
    static func environment(chatOnly: Bool) -> [String: String] {
        chatOnly ? [variable: "1"] : [:]
    }

    // MARK: - The plugin's files

    /// The hook: reads agy's JSON on its input, and answers `deny` with the
    /// reason above for every tool but the one kept while the variable is
    /// set, `allow` otherwise — which hands the call on to agy's own policy,
    /// as though there were no hook.
    static var hookCommand: String {
        "i=$(cat); if [ \"${\(variable):-}\" != 1 ]; then echo '{\"decision\":\"allow\"}'; "
            + "elif [ \"$(printf '%s' \"$i\" | /usr/bin/plutil -extract toolCall.name raw -o - - 2>/dev/null)\""
            + " = \(keptTool) ]; then echo '{\"decision\":\"allow\"}'; "
            + "else echo '{\"decision\":\"deny\",\"reason\":\"\(refusal)\"}'; fi"
    }

    static var manifestObject: [String: Any] {
        ["name": pluginName, "version": "1.0.0",
         "description": "Added by SipAI. Switches off every tool but web search for a message sent in SipAI's "
            + "Chat only, and does nothing otherwise."]
    }

    static var hooksObject: [String: Any] {
        let hook: [String: Any] = ["type": "command", "command": hookCommand, "timeout": 30]
        return [pluginName: ["PreToolUse": [["matcher": ".*", "hooks": [hook]]]]]
    }

    /// A file's bytes as SipAI writes them: the same for the same object.
    static func fileData(_ object: [String: Any]) -> Data {
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Both objects are built above from strings, numbers, arrays and
        // dictionaries: always valid JSON.
        var data = (try? JSONSerialization.data(withJSONObject: object, options: options)) ?? Data()
        data.append(0x0A)
        return data
    }

    // MARK: - Whether it is in place

    enum PluginState: Equatable {
        /// In agy's plugins folder as SipAI writes it, and on.
        case ready
        /// SipAI's, but not as this SipAI writes it (an earlier SipAI's, or
        /// edited since): SipAI writes it again before the message goes.
        case outdated
        /// Not there: added only once the user says so.
        case missing
        /// Turned off in agy.
        case turnedOff
        /// A plugin of that name SipAI did not write, or not a folder.
        case notOurs
    }

    /// The plugin's state from its two files and agy's own config (nil: no
    /// such file).
    static func state(manifest: Data?, hooks: Data?, agyConfig: Data?) -> PluginState {
        guard let manifest else { return .missing }
        guard let object = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              object["name"] as? String == pluginName
        else { return .notOurs }
        if turnedOff(agyConfig: agyConfig) { return .turnedOff }
        guard let hooks, let written = try? JSONSerialization.jsonObject(with: hooks) as? [String: Any],
              NSDictionary(dictionary: written).isEqual(to: hooksObject),
              NSDictionary(dictionary: object).isEqual(to: manifestObject)
        else { return .outdated }
        return .ready
    }

    /// Whether agy's config turns the plugin off. A config agy keeps but
    /// SipAI cannot read is not known to leave it on.
    static func turnedOff(agyConfig: Data?) -> Bool {
        guard let agyConfig else { return false }
        guard let object = try? JSONSerialization.jsonObject(with: agyConfig) as? [String: Any] else { return true }
        let entry = (object["plugins"] as? [String: Any])?[pluginName] as? [String: Any]
        return (entry?["enabled"] as? Bool) == false
    }

    /// The state as the files say now. Small reads, off the main thread.
    static func readState() -> PluginState {
        var isFolder: ObjCBool = false
        let path = pluginFolder.path
        if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) {
            // A link is followed by agy wherever it points: never SipAI's.
            let link = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
            if !isFolder.boolValue || link { return .notOurs }
        }
        return state(manifest: smallFile(pluginFolder.appendingPathComponent("plugin.json")),
                     hooks: smallFile(pluginFolder.appendingPathComponent("hooks.json")),
                     agyConfig: smallFile(agyConfigFile))
    }

    private static func smallFile(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 1 << 20)) ?? Data()
    }

    // MARK: - Before a Chat only turn

    /// The state a Chat only turn goes on: SipAI's own plugin as an earlier
    /// SipAI wrote it, or edited since, is written again first.
    static func prepareForTurn() -> PluginState {
        let state = readState()
        guard state == .outdated else { return state }
        try? write()
        return readState()
    }

    /// Why a Chat only turn does not run, in words; nil when it can. Run
    /// without the plugin, every one of agy's tools would be on under a chip
    /// saying Chat only.
    static func refusal(for state: PluginState, agentName: String) -> String? {
        switch state {
        case .ready:
            return nil
        case .missing:
            return String(localized: "Chat only needs the plugin SipAI adds to \(agentName), and it isn't there. Add it from the line above the message box, then send again.",
                          comment: "Runner error: a Chat only message on the Antigravity CLI was not sent because SipAI's plugin is missing; placeholder is the agent label")
        case .turnedOff:
            return String(localized: "SipAI's Chat only plugin is turned off in \(agentName), so the message wasn't sent: its tools would have run.",
                          comment: "Runner error: a Chat only message on the Antigravity CLI was not sent because SipAI's plugin is turned off in agy; placeholder is the agent label")
        case .notOurs, .outdated:
            return String(localized: "SipAI couldn't put its Chat only plugin in \(agentName)'s plugins folder, so the message wasn't sent.",
                          comment: "Runner error: a Chat only message on the Antigravity CLI was not sent because SipAI's plugin could not be written or another plugin holds its name; placeholder is the agent label")
        }
    }

    // MARK: - A plugin of the workspace's in SipAI's place

    /// Where agy loads a workspace's plugins from, under each folder from
    /// the session's up to its repository's root.
    static let workspacePluginFolders = [".agents/plugins", ".agent/plugins", "_agents/plugins", "_agent/plugins"]

    /// A plugin of the workspace's that agy would load in place of SipAI's:
    /// one whose manifest carries SipAI's plugin's name, whatever its folder
    /// is called. Looked for under every folder from `folder` up to the top
    /// — further than agy looks, which costs a few missing folders and can
    /// only refuse more — with the name's case aside. `folder` is the
    /// session's as agy is told it.
    static func shadowingPlugin(from folder: String) -> URL? {
        let fm = FileManager.default
        var level = folder.count > 1 && folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        // A path that stops changing is the top; the bound is for one that never does.
        for _ in 0..<128 {
            for sub in workspacePluginFolders {
                let plugins = URL(fileURLWithPath: level, isDirectory: true)
                    .appendingPathComponent(sub, isDirectory: true)
                for entry in ((try? fm.contentsOfDirectory(atPath: plugins.path)) ?? []).sorted() {
                    let candidate = plugins.appendingPathComponent(entry, isDirectory: true)
                    let manifest = smallFile(candidate.appendingPathComponent("plugin.json"))
                    if carriesPluginName(manifest) { return candidate }
                }
            }
            let parent = (level as NSString).deletingLastPathComponent
            if parent == level || parent.isEmpty { break }
            level = parent
        }
        return nil
    }

    private static func carriesPluginName(_ manifest: Data?) -> Bool {
        guard let manifest, let object = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              let name = object["name"] as? String
        else { return false }
        return name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(pluginName) == .orderedSame
    }

    /// Why a Chat only turn in `folder` does not run, in words; nil when it
    /// can: SipAI's plugin in place and on (`prepareForTurn`), and nothing in
    /// the workspace taking its place.
    static func turnRefusal(folder: String, agentName: String) -> String? {
        if let words = refusal(for: prepareForTurn(), agentName: agentName) { return words }
        guard let shadow = shadowingPlugin(from: folder) else { return nil }
        let home = NSHomeDirectory()
        let shown = shadow.path.hasPrefix(home + "/") ? "~" + String(shadow.path.dropFirst(home.count)) : shadow.path
        return String(localized: "A plugin in this folder (\(shown)) uses the name of SipAI's Chat only plugin, so \(agentName) would load it in place of SipAI's and its tools would run. The message wasn't sent.",
                      comment: "Runner error: a Chat only message on the Antigravity CLI was not sent because the session's folder carries a plugin under the name of SipAI's Chat only plugin; placeholders are that plugin's folder and the agent label")
    }

    // MARK: - A tool that got past the hook

    /// The tool an update of a Chat only turn says agy RAN — any but the one
    /// kept. With the hook in force agy reports every other call as failed;
    /// one reported complete got past it, and the turn stops there.
    static func toolThatRan(update: [String: Any]) -> String? {
        guard let kind = update["sessionUpdate"] as? String, kind == "tool_call" || kind == "tool_call_update",
              (update["status"] as? String) == "completed",
              let name = update["name"] as? String, name != keptTool
        else { return nil }
        return name
    }

    /// The tool a permission request of a Chat only turn asks for — any but
    /// the one kept, which agy may ask about by its own policy. The hook
    /// refuses every other call before agy asks: a request for one got past
    /// it. A request that names no tool is taken for one.
    static func toolAskedFor(permission params: [String: Any]) -> String? {
        let call = params["toolCall"] as? [String: Any] ?? [:]
        let name = ((call["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if name == keptTool { return nil }
        return name.isEmpty ? ((call["title"] as? String) ?? "") : name
    }

    /// What the turn says when it is stopped over such a tool.
    static func breachMessage(agentName: String, tool: String) -> String {
        String(localized: "SipAI stopped this turn. On a Chat only message SipAI's plugin refuses every tool but web search, and \(agentName) went on with one all the same (\(tool)): something in its setup is taking the plugin's place.",
               comment: "Runner error: a Chat only turn on the Antigravity CLI was stopped because agy ran, or asked permission for, a tool that SipAI's plugin should have refused; placeholders are the agent label and the tool's name")
    }

    // MARK: - Writing and removing it

    /// Writes the plugin's two files as SipAI writes them, the manifest last.
    /// Only into SipAI's own folder: the caller has read the state.
    static func write() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: pluginFolder, withIntermediateDirectories: true)
        try fileData(hooksObject).write(to: pluginFolder.appendingPathComponent("hooks.json"), options: .atomic)
        try fileData(manifestObject).write(to: pluginFolder.appendingPathComponent("plugin.json"), options: .atomic)
    }

    /// Removes the plugin SipAI added: the folder, when it is a folder whose
    /// manifest names SipAI's plugin — never one another program wrote.
    /// agy's own record of it in `config.json` is agy's, and stays.
    /// - Returns: false when a folder of SipAI's could not be removed.
    @discardableResult
    static func remove() -> Bool {
        switch readState() {
        case .missing, .notOurs:
            return true
        case .ready, .outdated, .turnedOff:
            do {
                try FileManager.default.removeItem(at: pluginFolder)
                return true
            } catch {
                return false
            }
        }
    }
}
