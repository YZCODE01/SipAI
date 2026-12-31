import Foundation

/// Claude Code moving a session to another model by itself. When a model's
/// safeguards refuse a message, claude runs the turn again on a fallback
/// model (Fable 5.2 → Opus 4.8, its own routing) and keeps that model for the
/// rest of the session: a `system` `model_refusal_fallback` record with
/// `scope: "session"`. Its terminal says so and runs every later message on
/// the fallback until the user picks a model; a resume restores the switched
/// model by itself — unless the command line names one.
///
/// SipAI names one with every message, so each message went back to the
/// model that refused, paid the refusals again, and was switched again. Kept
/// per session (`ConfigManager.agentSessionModelSwitch`), the switch decides
/// the next message the way claude's terminal does: while the user has picked
/// no model since, a send names none and claude's own resume runs the model
/// it switched to, and the chip names that model. A pick in the model menu
/// ends it. A pick of Default releases it instead: claude's resume would
/// restore the switched model again, so a Default send then names the
/// default (`AgentLaunchOptions.claudeDefaultModel`).
struct ClaudeModelSwitch: Equatable {
    /// The model that refused (`original_model`).
    var from: String
    /// The model claude switched the session to (`fallback_model`).
    var to: String
    /// The session's model pick when claude switched ("" for Default). The
    /// switch holds while the pick is the same.
    var pick: String
    /// The user picked Default since.
    var released: Bool = false

    /// Whether the switch still decides the session's model: claude's
    /// choice, until the user picks one.
    func holds(forPick current: String?) -> Bool {
        !released && (current ?? "") == pick
    }

    // MARK: - Claude's record

    /// What a `model_refusal_fallback` line on claude's stdout says.
    struct Record: Equatable {
        /// The refusing model and the one claude switched the SESSION to;
        /// nil for a switch of one subagent's or side question's answer
        /// alone (`scope: "local"`), which leaves the session's model as it
        /// was.
        var sessionSwitch: (from: String, to: String)?
        /// The messages claude took back: the refused partial reply as it
        /// was streamed, and its tool results. Claude never writes them to
        /// the transcript.
        var retracted: [String]

        static func == (lhs: Record, rhs: Record) -> Bool {
            lhs.sessionSwitch?.from == rhs.sessionSwitch?.from
                && lhs.sessionSwitch?.to == rhs.sessionSwitch?.to
                && lhs.retracted == rhs.retracted
        }
    }

    /// The record on one line of claude's stdout, which spells its fields
    /// snake_case (the transcript writes them camelCase). A record without a
    /// scope is an older claude's, which only switched the session.
    static func record(line: String) -> Record? {
        guard line.contains("model_refusal_fallback"),
              let start = line.firstIndex(of: "{"),
              let obj = (try? JSONSerialization.jsonObject(with: Data(line[start...].utf8))) as? [String: Any],
              (obj["type"] as? String) == "system",
              (obj["subtype"] as? String) == "model_refusal_fallback"
        else { return nil }
        let retracted = AgentSessionScanner.claudeRetractedMessages(ofRecord: obj)
        guard ((obj["scope"] as? String) ?? "session") == "session",
              let from = obj["original_model"] as? String, !from.isEmpty,
              let to = obj["fallback_model"] as? String, !to.isEmpty, to != from
        else { return Record(sessionSwitch: nil, retracted: retracted) }
        return Record(sessionSwitch: (from, to), retracted: retracted)
    }

    // MARK: - Kept in config, per session

    static func stored(_ change: ClaudeModelSwitch) -> [String: Any] {
        var out: [String: Any] = ["from": change.from, "to": change.to, "pick": change.pick]
        if change.released { out["released"] = true }
        return out
    }

    static func change(stored value: Any?) -> ClaudeModelSwitch? {
        guard let dict = value as? [String: Any],
              let from = dict["from"] as? String, let to = dict["to"] as? String, !to.isEmpty
        else { return nil }
        return ClaudeModelSwitch(from: from, to: to, pick: (dict["pick"] as? String) ?? "",
                                 released: (dict["released"] as? Bool) ?? false)
    }
}
