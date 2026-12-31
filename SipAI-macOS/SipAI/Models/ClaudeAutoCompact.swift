import Foundation

/// Claude Code's auto-compact window: the part of a model's context window
/// claude works within. Claude compacts the conversation a little before
/// that window is full (`autoCompactThreshold`), and the window need not be
/// the model's whole window: claude picks one per model by itself, and a
/// setting of its own moves it — per model through `/autocompact` (which
/// writes `modelSettings.<id>.autoCompactWindow`), for every model through
/// `autoCompactWindow`, over every setting through
/// `CLAUDE_CODE_AUTO_COMPACT_WINDOW`. With auto-compact off claude works
/// within the model's whole window.
///
/// No file says which window is in force: claude resolves it per session,
/// from those settings and a default its own server can change. So SipAI
/// asks claude during a turn (`get_context_usage` on the turn's open input,
/// which makes no request of its own) and keeps the answer per model. The
/// composer's context chip divides by it, as claude's own `/context` and
/// status line count against it, and the Help card changes it through
/// `/autocompact`, the command claude's own terminal offers for it.
enum ClaudeAutoCompact {
    /// The oldest claude measured to state the window and to set it per
    /// model.
    static let floor = "2.1.335"

    /// Whether the installed claude has the window — told positively: at
    /// least the floor, and its `--help` lists `--autocompact`
    /// (`ChatOnlyAvailability.ClaudeHelp.listsAutocompact`). A version not
    /// read yet answers no. Nothing is asked of a claude that answers no: an
    /// older claude takes `/autocompact` for an ordinary message and sends
    /// it to the model, and a request it does not know is refused.
    static func offered(installedClaude: String?, flagListed: Bool) -> Bool {
        flagListed && ChatOnlyAvailability.versionAtLeast(installedClaude, floor)
    }

    // MARK: - What claude states

    /// What claude states about the window of the model it is running.
    struct Answer: Equatable {
        /// The full model id claude was running.
        var model: String
        /// The window claude works within (`rawMaxTokens`): its auto-compact
        /// window, or the model's whole window with auto-compact off.
        var window: Int
        /// Where claude compacts (`autoCompactThreshold`). nil with
        /// auto-compact off, and after a change made from the Help card
        /// until the next message states it.
        var threshold: Int?
        /// Who set the window, in claude's own word (`autocompactSource`).
        var source: String
        /// Whether claude compacts by itself (`isAutoCompactEnabled`).
        var compactsAutomatically: Bool
        /// Claude's own window for the model (`autoWindow`), which claude
        /// states only while it is the one in force. Kept across later
        /// answers (`merged`), so going back to it has a figure before the
        /// next message states one.
        var automaticWindow: Int?
        /// The folder of the turn that stated it. A change from the Help
        /// card runs there, so claude says when a setting of that folder's
        /// own outranks the one the change writes. nil for an answer read
        /// without a message.
        var folder: String? = nil
        /// Claude's own words for the window when it was read without a
        /// message (`/autocompact` with no value). That answer rounds its
        /// figures ("1.1m") and states no compaction point, so the card
        /// shows these words until a message states the figures.
        var said: String? = nil

        enum Setter: Equatable {
            /// Claude's own choice for the model: a default claude's server
            /// rolls out (`experiment`), or, in a claude that has not got
            /// it, the model's own window (`model-default`).
            case automatic
            /// A settings file, or claude's own `--autocompact` flag.
            case settings
            /// `CLAUDE_CODE_AUTO_COMPACT_WINDOW`, which outranks every
            /// setting: a change written to the settings changes nothing.
            case environment
        }

        var setter: Setter {
            switch source {
            case "settings": return .settings
            case "env": return .environment
            default: return .automatic
            }
        }
    }

    /// A turn's one question, asked once the turn's first request has been
    /// answered — by then claude has resolved the window for the session.
    struct Ask: Equatable {
        let requestId: String
        var sent = false

        static func make() -> Ask {
            Ask(requestId: "sipai-context-window-" + UUID().uuidString)
        }
    }

    /// The request, as a line of claude's stream-json input.
    /// `detail: "summary"` answers from figures claude already has; without
    /// it claude counts each part of the context with a request of its own.
    static func requestLine(requestId: String) -> String {
        line(["type": "control_request",
              "request_id": requestId,
              "request": ["subtype": "get_context_usage", "detail": "summary"]])
    }

    /// Claude's answer to that request: a `control_response` naming it, with
    /// `subtype: "success"`. Another request's answer, a refusal, or a
    /// window that is no positive number is no answer.
    static func answer(line: String, requestId: String) -> Answer? {
        guard line.contains("control_response"), line.contains(requestId),
              let start = line.firstIndex(of: "{"),
              let obj = (try? JSONSerialization.jsonObject(
                  with: Data(line[start...].trimmingCharacters(in: .whitespacesAndNewlines).utf8)))
                as? [String: Any],
              (obj["type"] as? String) == "control_response",
              let response = obj["response"] as? [String: Any],
              (response["request_id"] as? String) == requestId,
              (response["subtype"] as? String) == "success",
              let body = response["response"] as? [String: Any]
        else { return nil }
        // Claude's own client reads `rawMaxTokens` and falls back to
        // `maxTokens` when it is absent.
        let window = positive(body["rawMaxTokens"]) ?? positive(body["maxTokens"])
        guard let window, let model = body["model"] as? String, !model.isEmpty else { return nil }
        return Answer(model: model,
                      window: window,
                      threshold: positive(body["autoCompactThreshold"]),
                      source: (body["autocompactSource"] as? String) ?? "model-default",
                      compactsAutomatically: (body["isAutoCompactEnabled"] as? Bool) ?? false,
                      automaticWindow: positive(body["autoWindow"]))
    }

    /// A newer answer for the same model keeps the automatic window an
    /// earlier one stated, since claude states it only while it is in force.
    /// An answer read without a message never replaces one a message
    /// stated: its figures are rounded and it names no compaction point.
    static func merged(_ new: Answer, over old: Answer?) -> Answer {
        guard let old, old.model == new.model else { return new }
        if new.said != nil, old.said == nil { return old }
        guard new.automaticWindow == nil else { return new }
        var out = new
        out.automaticWindow = old.automaticWindow
        return out
    }

    // MARK: - Kept in config, per model

    static func stored(_ answer: Answer) -> [String: Any] {
        var out: [String: Any] = ["window": answer.window,
                                  "source": answer.source,
                                  "compacts": answer.compactsAutomatically]
        if let threshold = answer.threshold { out["threshold"] = threshold }
        if let automatic = answer.automaticWindow { out["automatic_window"] = automatic }
        if let folder = answer.folder { out["folder"] = folder }
        if let said = answer.said { out["said"] = said }
        return out
    }

    static func answer(stored value: Any?, model: String) -> Answer? {
        guard let dict = value as? [String: Any], let window = positive(dict["window"]) else { return nil }
        return Answer(model: model,
                      window: window,
                      threshold: positive(dict["threshold"]),
                      source: (dict["source"] as? String) ?? "model-default",
                      compactsAutomatically: (dict["compacts"] as? Bool) ?? true,
                      automaticWindow: positive(dict["automatic_window"]),
                      folder: dict["folder"] as? String,
                      said: dict["said"] as? String)
    }

    // MARK: - Changing it: claude's own /autocompact

    enum Setting: Equatable {
        /// A window of this many tokens; claude caps it at the model's own.
        case window(Int)
        /// Claude's own choice for the model.
        case automatic

        /// The value as `/autocompact` takes it.
        var commandValue: String {
            switch self {
            case .window(let tokens): return String(tokens)
            case .automatic: return "auto"
            }
        }
    }

    /// `claude -p "/autocompact <value>" --model <id>`: the command claude's
    /// own terminal has for this, answered by claude itself — no request to
    /// the model, and `--no-session-persistence` leaves no transcript. It is
    /// per model, as in claude's terminal: it writes
    /// `modelSettings.<model>.autoCompactWindow` in the user's settings. The
    /// MCP flags keep the user's servers from being started for it, and
    /// `disableAllHooks` — claude's own setting, given for this process
    /// alone — the user's hooks from running: a claude started only to run
    /// the one command would otherwise run their session-start hooks each
    /// time the card or a session opens.
    static func commandArguments(_ setting: Setting, model: String) -> [String] {
        arguments(prompt: "/autocompact " + setting.commandValue, model: model)
    }

    /// The same command with no value, which claude answers with the window
    /// in force for the model and who set it — again with no request to the
    /// model.
    static func readArguments(model: String) -> [String] {
        arguments(prompt: "/autocompact", model: model)
    }

    /// `--mcp-config` takes a list, which the flag after it closes.
    private static func arguments(prompt: String, model: String) -> [String] {
        ["-p", prompt, "--model", model,
         "--output-format", "stream-json", "--verbose", "--no-session-persistence",
         "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
         "--settings", #"{"disableAllHooks":true}"#]
    }

    /// Where the command runs: a folder of its own, so no project's
    /// settings are read for it.
    static var commandDirectory: URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sipai-claude-settings", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// What claude's answer to a change says.
    enum ChangeOutcome: Equatable {
        /// "Auto-compact window for <model> set to …": the window in force.
        case landed
        /// "… set to …, but a higher-priority override is active (…)": the
        /// setting was written, and a setting that outranks it — the
        /// folder's own, or one claude was started with — keeps the window
        /// it names.
        case outranked
        /// Anything else: a value claude cannot use ("Couldn't parse …"),
        /// answered as an ordinary answer, or another sentence.
        case refused
    }

    /// Claude's sentence is the only thing that tells the three apart.
    static func changeOutcome(_ text: String) -> ChangeOutcome {
        let first = text.split(separator: "\n").first.map(String.init) ?? text
        guard first.hasPrefix("Auto-compact window for "), first.contains(" set to ") else { return .refused }
        return first.contains("but a higher-priority override is active") ? .outranked : .landed
    }

    /// Claude's answer to the read: "Auto-compact window for Opus 5.5: auto
    /// (400k tokens)", "…: 600k tokens (from settings)", "…: 2m tokens (from
    /// settings) · capped to 1m by model". A bare "auto" is the model's whole
    /// window — what the chip divides by without an answer — so it is no
    /// answer, as is any other line.
    static func answer(read text: String, model: String) -> Answer? {
        let lines = text.split(separator: "\n").map(String.init)
        guard let first = lines.first, first.hasPrefix("Auto-compact window for "),
              let colon = first.range(of: ": ", options: .backwards) else { return nil }
        var rest = String(first[colon.upperBound...])
        var cap: Int? = nil
        if let capped = rest.range(of: " \u{00B7} capped to ") {
            cap = tokens(rest[capped.upperBound...].split(separator: " ").first.map(String.init) ?? "")
            rest = String(rest[..<capped.lowerBound])
        }
        let source: String
        let figure: Int?
        if rest.hasPrefix("auto ("), rest.hasSuffix(" tokens)") {
            source = "auto"
            figure = tokens(String(rest.dropFirst("auto (".count).dropLast(" tokens)".count)))
        } else if let open = rest.range(of: " tokens ("), rest.hasSuffix(")"),
                  let origin = readOrigins[String(rest[open.upperBound...].dropLast())] {
            source = origin
            figure = tokens(String(rest[..<open.lowerBound]))
        } else {
            return nil
        }
        guard let figure else { return nil }
        let window = cap.map { min($0, figure) } ?? figure
        return Answer(model: model, window: window, threshold: nil, source: source,
                      compactsAutomatically: !lines.contains("Auto-compact is off (see /config)"),
                      automaticWindow: source == "auto" ? window : nil,
                      folder: nil, said: first)
    }

    /// The read's words for who set the window, in claude's own wording.
    private static let readOrigins = [
        "from settings": "settings",
        "from CLAUDE_CODE_AUTO_COMPACT_WINDOW": "env",
        "default for this model": "model-default",
        "default for an unrecognized model": "unknown-model",
    ]

    /// Claude's way of writing a count of tokens: "400k", "1.1m", "123.5k".
    static func tokens(_ text: String) -> Int? {
        let lower = text.lowercased()
        let scale: Double
        let number: Substring
        if lower.hasSuffix("k") {
            scale = 1_000; number = lower.dropLast()
        } else if lower.hasSuffix("m") {
            scale = 1_000_000; number = lower.dropLast()
        } else {
            scale = 1; number = Substring(lower)
        }
        guard let value = Double(number), value > 0 else { return nil }
        return Int((value * scale).rounded())
    }

    /// What is known about the model once a change landed: the window the
    /// setting names, capped at the model's whole window; back to automatic,
    /// the automatic window claude last stated, or nothing until the next
    /// message states it. Where claude compacts is claude's to state, at the
    /// next message.
    static func afterChange(_ setting: Setting, model: String, wholeWindow: Int?,
                            previous: Answer?) -> Answer? {
        switch setting {
        case .window(let tokens):
            return Answer(model: model,
                          window: wholeWindow.map { min(tokens, $0) } ?? tokens,
                          threshold: nil,
                          source: "settings",
                          compactsAutomatically: previous?.compactsAutomatically ?? true,
                          automaticWindow: previous?.automaticWindow,
                          folder: previous?.folder)
        case .automatic:
            guard let automatic = previous?.automaticWindow else { return nil }
            return Answer(model: model,
                          window: automatic,
                          threshold: nil,
                          source: "auto",
                          compactsAutomatically: previous?.compactsAutomatically ?? true,
                          automaticWindow: automatic,
                          folder: previous?.folder)
        }
    }

    /// What the Help card offers for a model. Nothing while auto-compact is
    /// off (claude then uses the whole window) or while the environment
    /// sets the window (it outranks a setting); otherwise the model's whole
    /// window when the one in force is smaller, and claude's own choice when
    /// a setting is in force.
    struct Offer: Equatable {
        var wholeWindow: Int?
        var backToAutomatic: Bool
    }

    static func offer(for answer: Answer, wholeWindow: Int?) -> Offer {
        guard answer.compactsAutomatically, answer.setter != .environment else {
            return Offer(wholeWindow: nil, backToAutomatic: false)
        }
        let raise = wholeWindow.flatMap { $0 > answer.window ? $0 : nil }
        return Offer(wholeWindow: raise, backToAutomatic: answer.setter == .settings)
    }

    // MARK: - Helpers

    private static func positive(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, number.intValue > 0 else { return nil }
        return number.intValue
    }

    private static func line(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return "" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}
