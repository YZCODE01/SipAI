// AntigravityUsage.swift
// The Antigravity CLI's (`agy`) plan usage, as agy's own print mode answers
// it. `agy -p /usage --output-format json` and `agy -p /credits …` are
// answered by agy itself — no agent turn, no quota spent, no conversation
// left behind — where the same words sent over agy's ACP front end are an
// ordinary prompt the model answers. Each is agy's own process, with agy's
// own sign-in.
//
// Three hazards, each of which the order of `read` answers:
//
//  * A print run starts agy's own self-updater unless the environment says
//    `AGY_CLI_DISABLE_AUTO_UPDATE=true` — spelled exactly so: `1` and `TRUE`
//    leave the updater on. Reading the figures must not update the tool.
//  * A print run with no sign-in starts agy's interactive Google sign-in,
//    which opens the browser. So the figures are read only after agy has
//    answered, over ACP, that it is signed in (`signedIn`, which the monitor
//    answers with `AntigravityAccount.probe`).
//  * On a Gemini API key agy refuses the command in its own words, with exit
//    code 2. The account is then a key, which has no plan limits to show.
//
// The figures are agy's: per group of models, a weekly and a 5-hour limit,
// each with the share LEFT and when it resets. A reset at the Unix epoch is
// no reset: a window nothing has been used from.

import Foundation

/// What agy says about its plan beyond the rows: its own explanation of the
/// limits, which models each group holds, its credits and where to get more.
/// Settings → Usage draws it.
struct AntigravityUsageDetail: Equatable {
    struct Group: Equatable {
        let name: String
        /// agy's own sentence naming the group's models.
        let models: String?
    }

    var explanation: String?
    var groups: [Group] = []
    /// The credits left (`/credits`), whatever their number.
    var remainingCredits: Int?
    /// agy's own page for more credits (`/credits`' `upgrade_uri`).
    var upgradePage: URL?
}

enum AntigravityUsage {
    /// Each print run's bound. A signed-in read answers in a few seconds and
    /// an offline one, with agy's own failure, in under ten.
    nonisolated static let ceiling: TimeInterval = 30

    /// The oldest agy whose answers and updater switch were measured.
    nonisolated static let floor = CLIVersion.parse("1.5.14")

    nonisolated static let environment = ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"]

    nonisolated static func arguments(command: String) -> [String] {
        ["-p", "/" + command, "--output-format", "json"]
    }

    nonisolated static func offered(installed: CLIVersion?) -> Bool {
        guard let installed, let floor else { return false }
        return installed >= floor
    }

    /// What one read found.
    struct Reading: Equatable {
        /// `.plan` once figures came back, `.apiKey` on agy's refusal for a
        /// key, `.signedOut` when agy said so; `.unknown` decides nothing.
        var kind: PlanAccountKind = .unknown
        var rows: [PlanUsageRow] = []
        var notes: [PlanUsageNote] = []
        var detail: AntigravityUsageDetail?
        /// agy's own words when it could not report, else SipAI's.
        var failure: String?
    }

    /// agy's presence question (`session/list`) answers "signed in", never on
    /// which account: a Google plan, a business account and a Gemini API key
    /// list alike. A key agy's own usage read found therefore stands against
    /// that answer, until agy answers otherwise — a sign-out, or a read that
    /// brings figures.
    nonisolated static func presence(_ answer: PlanAccountKind, over kept: PlanAccountKind?) -> PlanAccountKind {
        if answer == .plan(name: nil), kept == .apiKey { return .apiKey }
        return answer
    }

    // MARK: The read

    /// The installed version first, then whether agy is signed in, then the
    /// figures and the credits. Nothing runs in print mode unless agy has
    /// just said it is signed in (`signedIn`). A version that could not be
    /// read is not an old one: the card then says what agy printed instead
    /// (`startFailure`), or that it did not answer — never to update it.
    nonisolated static func read(
        binary: String, scratchDirectory: URL, installed: CLIVersion?, startFailure: String?,
        signedIn: () async -> PlanAccountKind
    ) async -> Reading {
        guard let installed else {
            return Reading(failure: startFailure.flatMap(CLIStartFailure.reason(in:)) ?? didNotAnswer)
        }
        guard offered(installed: installed) else {
            return Reading(failure: needsNewerVersion)
        }
        switch await signedIn() {
        case .signedOut:
            return Reading(kind: .signedOut)
        case .unknown:
            return Reading(failure: didNotAnswer)
        case .plan, .apiKey:
            break
        }
        let usage = await run(binary: binary, command: "usage", scratchDirectory: scratchDirectory)
        var reading = parseUsage(output: usage.output, exitCode: usage.exitCode)
        guard reading.kind.isPlan else { return reading }
        let credits = await run(binary: binary, command: "credits", scratchDirectory: scratchDirectory)
        if let found = parseCredits(output: credits.output) {
            // The window shows credits only where there are some; Settings →
            // Usage shows the number either way, beside agy's page for more.
            if found.remaining > 0 { reading.notes.append(.remainingCredits(found.remaining)) }
            reading.detail?.remainingCredits = found.remaining
            reading.detail?.upgradePage = found.upgradePage
        }
        return reading
    }

    private nonisolated static func run(
        binary: String, command: String, scratchDirectory: URL
    ) async -> AgentCLIProbe.RunResult {
        await AgentCLIProbe.run(binary: binary, arguments: arguments(command: command),
                                ceiling: ceiling, outputCap: 64 * 1024,
                                extraEnvironment: environment,
                                currentDirectory: scratchDirectory.path,
                                onSpawn: { _ in })
    }

    // MARK: The answers

    /// `/usage`'s answer: the JSON object agy prints on stdout (its own
    /// `error:` line may follow on the same pipe) and the process's exit code.
    nonisolated static func parseUsage(output: String, exitCode: Int32?) -> Reading {
        guard let answer = answerObject(in: output) else {
            return Reading(failure: CLIStartFailure.reason(in: output) ?? didNotAnswer)
        }
        guard (answer["status"] as? String) == "SUCCESS" else {
            let words = (answer["error"] as? String).flatMap(nonEmpty)
            if exitCode == 2, let words, words.contains("Gemini API key") {
                return Reading(kind: .apiKey)
            }
            return Reading(failure: words ?? didNotAnswer)
        }
        guard let command = answer["command"] as? [String: Any],
              let data = command["data"] as? [String: Any],
              let groups = data["groups"] as? [Any]
        else { return Reading(failure: unreadableShape) }

        var rows: [PlanUsageRow] = []
        var detail = AntigravityUsageDetail(explanation: (data["description"] as? String).flatMap(nonEmpty))
        for case let group as [String: Any] in groups {
            guard let name = (group["name"] as? String).flatMap(nonEmpty) else { continue }
            detail.groups.append(.init(name: name, models: (group["description"] as? String).flatMap(nonEmpty)))
            for case let bucket as [String: Any] in group["buckets"] as? [Any] ?? [] {
                guard let remaining = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue else { continue }
                let window = (bucket["window"] as? String).flatMap(planWindow)
                let limitName = (bucket["name"] as? String).flatMap(nonEmpty)
                // Named by the group and SipAI's word for the window; a window
                // SipAI does not read keeps agy's own name for the limit.
                let label = window == nil ? [name, limitName].compactMap { $0 }.joined(separator: " · ") : name
                let reset = (bucket["reset_time"] as? String).flatMap(resetDate)
                let left = Int((min(1, max(0, remaining)) * 100).rounded())
                rows.append(PlanUsageRow(label: label, window: window, resetDate: reset, remainingPercent: left))
            }
        }
        var reading = Reading(kind: .plan(name: nil), rows: rows, detail: detail)
        if rows.isEmpty { reading.notes = [.noUsageData] }
        return reading
    }

    /// `/credits`' answer: the credits left and agy's page for more, or nil
    /// when agy gave none (a refusal, a failure).
    nonisolated static func parseCredits(output: String) -> (remaining: Int, upgradePage: URL?)? {
        guard let answer = answerObject(in: output), (answer["status"] as? String) == "SUCCESS",
              let data = (answer["command"] as? [String: Any])?["data"] as? [String: Any],
              let remaining = (data["remaining_credits"] as? NSNumber)?.intValue
        else { return nil }
        let page = (data["upgrade_uri"] as? String).flatMap(URL.init(string:))
        return (remaining, page)
    }

    /// The first line that is a JSON object with agy's result keys.
    private nonisolated static func answerObject(in output: String) -> [String: Any]? {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("{"),
                  let object = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any],
                  object["status"] != nil
            else { continue }
            return object
        }
        return nil
    }

    /// agy's window names: `weekly`, `daily`, and a count with a unit
    /// (`5h`, `30m`, `7d`).
    private nonisolated static func planWindow(_ text: String) -> PlanWindow? {
        switch text {
        case "weekly": return PlanWindow(duration: 1, unit: .week)
        case "daily": return PlanWindow(duration: 1, unit: .day)
        default: break
        }
        guard let unitCharacter = text.last, let count = Int(text.dropLast()), count > 0 else { return nil }
        switch unitCharacter {
        case "m": return .minutes(count)
        case "h": return .minutes(count * 60)
        case "d": return .minutes(count * 1440)
        case "w": return .minutes(count * 10080)
        default: return nil
        }
    }

    private nonisolated static func resetDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var date = formatter.date(from: text)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            date = formatter.date(from: text)
        }
        guard let date, date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }

    private nonisolated static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated static var didNotAnswer: String {
        String(localized: "The command-line tool did not answer.",
               comment: "Plan-usage card: the agent's own process produced no answer")
    }

    private nonisolated static var unreadableShape: String {
        String(localized: "The answer was in a shape SipAI does not read.",
               comment: "Plan-usage card: the agent's usage answer did not parse")
    }

    private nonisolated static var needsNewerVersion: String {
        String(localized: "Needs a newer version of this agent. Update it in Settings → Updates.",
               comment: "Plan-usage card: the installed Antigravity CLI is older than the one SipAI reads usage from")
    }
}
