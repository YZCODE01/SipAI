// TurnClock harness — what the composer's turn clock reads off each agent's
// record. See run.sh for what each section pins and why.
//
// Fixtures are built in each tool's own record shapes with synthetic
// content: claude's user, assistant, tool-result, task-notification,
// attachment and request records; codex's `task_started` /
// `task_complete`; kimi's `turn.prompt` / `turn.ended` /
// `prompt.completed`.
//
// Arguments: <work-dir> <AgentSessionView.swift>
import Foundation

let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

var passed = 0
var failed = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok {
        passed += 1
        print("  ok    \(name)")
    } else {
        failed += 1
        let d = detail()
        print("  FAIL  \(name)" + (d.isEmpty ? "" : "\n        \(d)"))
    }
}

func json(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
           as: UTF8.self)
}

func write(_ name: String, _ lines: [String]) -> URL {
    let url = work.appendingPathComponent(name)
    try! (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    return url
}

let formatter = ISO8601DateFormatter()
formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
let t0 = Date(timeIntervalSince1970: 1_790_000_000)
func stamp(_ seconds: TimeInterval) -> String { formatter.string(from: t0.addingTimeInterval(seconds)) }
func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

// MARK: - Claude records

enum Claude {
    /// The user's own message, as a SipAI send records it.
    static func prompt(_ text: String, at s: TimeInterval) -> String {
        json(["parentUuid": NSNull(), "isSidechain": false, "promptId": UUID().uuidString,
              "type": "user", "uuid": UUID().uuidString, "timestamp": stamp(s),
              "permissionMode": "default", "promptSource": "sdk", "turnOrigin": "sdk",
              "userType": "external", "entrypoint": "sdk-cli", "cwd": "/tmp/example-project",
              "sessionId": "session", "message": ["role": "user", "content": text]])
    }
    /// The notice claude writes as the user when a background task it
    /// started has finished, opening a turn of its own to report it.
    static func taskNotice(at s: TimeInterval) -> String {
        let text = "<task-notification>\n<task-id>b0example</task-id>\n"
            + "<tool-use-id>toolu_example</tool-use-id>\n<output-file>/tmp/example-output</output-file>\n"
            + "<status>completed</status>\n<summary>Background command \"sleep 60\" completed (exit code 0)"
            + "</summary>\n</task-notification>"
        return json(["parentUuid": NSNull(), "isSidechain": false, "promptId": UUID().uuidString,
                     "type": "user", "uuid": UUID().uuidString, "timestamp": stamp(s),
                     "permissionMode": "default", "promptSource": "system",
                     "turnOrigin": "task_notification",
                     "origin": ["kind": "task-notification", "producer": "session-task", "runId": "run0"],
                     "userType": "external", "entrypoint": "sdk-cli", "cwd": "/tmp/example-project",
                     "sessionId": "session", "message": ["role": "user", "content": text]])
    }
    /// A finished task's notice handed to the model with its next request,
    /// mid-turn: an attachment, never a user record.
    static func queuedNotice(at s: TimeInterval) -> String {
        json(["type": "attachment", "uuid": UUID().uuidString, "timestamp": stamp(s), "isSidechain": false,
              "attachment": ["type": "queued_command", "prompt": "<task-notification>…</task-notification>",
                             "commandMode": "task-notification", "origin": ["kind": "task-notification"]]])
    }
    static func interrupted(at s: TimeInterval) -> String {
        json(["isSidechain": false, "type": "user", "uuid": UUID().uuidString, "timestamp": stamp(s),
              "message": ["role": "user", "content": [["type": "text", "text": "[Request interrupted by user]"]]]])
    }
    static func compactSummary(at s: TimeInterval) -> String {
        json(["isSidechain": false, "type": "user", "isCompactSummary": true, "uuid": UUID().uuidString,
              "timestamp": stamp(s),
              "message": ["role": "user", "content": "This session is being continued from a previous conversation."]])
    }
    static func toolUse(_ id: String, name: String = "Bash", at s: TimeInterval) -> String {
        json(["isSidechain": false, "type": "assistant", "uuid": UUID().uuidString, "timestamp": stamp(s),
              "message": ["model": "claude-example", "role": "assistant", "stop_reason": "tool_use",
                          "content": [["type": "tool_use", "id": id, "name": name,
                                       "input": ["command": "ls"]]],
                          "usage": ["input_tokens": 10, "output_tokens": 2]]])
    }
    static func toolResult(_ id: String, at s: TimeInterval, padding: Int = 0) -> String {
        json(["isSidechain": false, "type": "user", "uuid": UUID().uuidString, "timestamp": stamp(s),
              "toolUseResult": ["stdout": "done"],
              "message": ["role": "user",
                          "content": [["tool_use_id": id, "type": "tool_result",
                                       "content": padding > 0 ? String(repeating: "x", count: padding) : "done"]]]])
    }
    static func answer(at s: TimeInterval) -> String {
        json(["isSidechain": false, "type": "assistant", "uuid": UUID().uuidString, "timestamp": stamp(s),
              "message": ["model": "claude-example", "role": "assistant", "stop_reason": "end_turn",
                          "content": [["type": "text", "text": "Done."]],
                          "usage": ["input_tokens": 10, "output_tokens": 2]]])
    }
    /// The request records claude writes beside each API call: opening
    /// `{"type":"api-request`, never part of the conversation.
    static func requestRecords(_ id: String, bytes: Int) -> [String] {
        let system = String(repeating: "s", count: bytes)
        return [
            #"{"type":"api-request","id":"req_\#(id)","params":{"system":"\#(system)","tools":[]},"sessionId":"session","timestamp":"2026-10-01T10:00:00.000Z","version":1}"#,
            #"{"type":"api-request-blob","hash":"blob\#(id)","message":{"role":"user","content":"b"},"sessionId":"session"}"#,
        ]
    }
    /// A run of tool calls whose results add up to `bytes` of conversation,
    /// between `from` and `to` seconds.
    static func toolRun(bytes: Int, from: TimeInterval, to: TimeInterval, tag: String) -> [String] {
        let calls = 40
        let each = bytes / calls
        var lines: [String] = []
        for call in 0..<calls {
            let s = from + (to - from) * Double(call) / Double(calls)
            lines.append(toolUse("\(tag)\(call)", at: s))
            lines.append(toolResult("\(tag)\(call)", at: s + 1, padding: each))
        }
        return lines
    }
}

let megabyte = 1024 * 1024

print("\n1. Claude Code — the newest turn's length on reopen, and its start for a turn run elsewhere")

let plain = write("plain.jsonl", [
    Claude.prompt("First question", at: 0), Claude.toolUse("a", at: 2), Claude.toolResult("a", at: 60),
    Claude.answer(at: 70),
])
check("control: a short turn is timed from the user's message to its answer",
      AgentSessionScanner.lastTurnDurationSeconds(of: plain) == 70,
      "got \(AgentSessionScanner.lastTurnDurationSeconds(of: plain))")

// A long turn: its opening message sits behind five megabytes of tool
// output, well past the widest window the reader used to look in.
let far = write("far.jsonl", [Claude.prompt("Earlier", at: 0), Claude.answer(at: 10),
                              Claude.prompt("A long job", at: 100)]
                + Claude.toolRun(bytes: 5 * megabyte, from: 101, to: 1_000, tag: "far")
                + [Claude.answer(at: 1_100)])
let farLength = AgentSessionScanner.lastTurnDurationSeconds(of: far)
check("a turn whose message sits five megabytes back is still timed (the chip does not disappear)",
      farLength == 1_000, "got \(farLength)")
let farStart = AgentSessionScanner.lastTurnStartDate(of: far)
check("…and its start is found, for the clock of a turn run elsewhere and the sidebar's time",
      farStart == at(100), "got \(String(describing: farStart))")

// The same turn with claude's request records between its calls: they are
// no part of the conversation, and the reach is counted without them.
var requested: [String] = [Claude.prompt("Earlier", at: 0), Claude.answer(at: 10),
                           Claude.prompt("A job with requests", at: 100)]
for call in 0..<20 {
    requested += Claude.requestRecords("r\(call)", bytes: 1_200_000)
    requested.append(Claude.toolUse("rq\(call)", at: 101 + Double(call) * 10))
    requested.append(Claude.toolResult("rq\(call)", at: 102 + Double(call) * 10, padding: 20_000))
}
requested.append(Claude.answer(at: 400))
let withRequests = write("requests.jsonl", requested)
check("control: request records between the calls are walked past (24 MB of them, 0.4 MB of conversation)",
      AgentSessionScanner.lastTurnDurationSeconds(of: withRequests) == 300
        && AgentSessionScanner.lastTurnStartDate(of: withRequests) == at(100),
      "got \(AgentSessionScanner.lastTurnDurationSeconds(of: withRequests)) / "
        + "\(String(describing: AgentSessionScanner.lastTurnStartDate(of: withRequests)))")

// A turn background tasks kept going: claude answers while the task runs,
// then opens a turn of its own on the task's notice and reports. The live
// clock counts the whole of it, from the user's message.
let reported = write("reported.jsonl", [
    Claude.prompt("Earlier", at: -200), Claude.answer(at: -150),
    Claude.prompt("Run the sweep in the background and report", at: 0),
    Claude.toolUse("bg", at: 5), Claude.toolResult("bg", at: 6), Claude.answer(at: 100),
    Claude.taskNotice(at: 500), Claude.toolUse("rd", at: 505), Claude.toolResult("rd", at: 506),
    Claude.answer(at: 560),
])
let reportedLength = AgentSessionScanner.lastTurnDurationSeconds(of: reported)
check("a background task's report belongs to the turn that started the task (560 s, not the report's 60 s)",
      reportedLength == 560, "got \(reportedLength)")
check("…and the turn starts at the user's message, not at the notice",
      AgentSessionScanner.lastTurnStartDate(of: reported) == at(0),
      "got \(String(describing: AgentSessionScanner.lastTurnStartDate(of: reported)))")

let reportedTwice = write("reported-twice.jsonl", [
    Claude.prompt("Two jobs", at: 0), Claude.answer(at: 100),
    Claude.taskNotice(at: 500), Claude.answer(at: 560),
    Claude.taskNotice(at: 900), Claude.answer(at: 950),
])
check("several reports: still one turn, from the user's message to the last report's end",
      AgentSessionScanner.lastTurnDurationSeconds(of: reportedTwice) == 950,
      "got \(AgentSessionScanner.lastTurnDurationSeconds(of: reportedTwice))")

// A long turn of reports: the notices are recent, the user's message lies
// behind them all.
let farReports = write("far-reports.jsonl", [Claude.prompt("Long sweep", at: 0)]
                       + Claude.toolRun(bytes: 5 * megabyte, from: 1, to: 2_000, tag: "fr")
                       + [Claude.answer(at: 2_100), Claude.taskNotice(at: 3_000), Claude.answer(at: 3_050)])
check("reports at the end of a long turn: timed from the user's message five megabytes back",
      AgentSessionScanner.lastTurnDurationSeconds(of: farReports) == 3_050
        && AgentSessionScanner.lastTurnStartDate(of: farReports) == at(0),
      "got \(AgentSessionScanner.lastTurnDurationSeconds(of: farReports)) / "
        + "\(String(describing: AgentSessionScanner.lastTurnStartDate(of: farReports)))")

let queued = write("queued.jsonl", [
    Claude.prompt("Earlier", at: -100), Claude.answer(at: -90),
    Claude.prompt("Work while a task runs", at: 0), Claude.toolUse("q", at: 5),
    Claude.queuedNotice(at: 30), Claude.toolResult("q", at: 31), Claude.answer(at: 80),
])
check("control: a notice handed to the model mid-turn is an attachment and changes nothing",
      AgentSessionScanner.lastTurnDurationSeconds(of: queued) == 80,
      "got \(AgentSessionScanner.lastTurnDurationSeconds(of: queued))")

let running = write("running.jsonl", [
    Claude.prompt("Finished", at: 0), Claude.answer(at: 40),
    Claude.prompt("Still working", at: 100), Claude.toolUse("r", at: 105),
])
check("control: with the newest turn still running, the clock rests on the turn before it",
      AgentSessionScanner.lastTurnDurationSeconds(of: running) == 40,
      "got \(AgentSessionScanner.lastTurnDurationSeconds(of: running))")
check("…and the running turn's start is its own message",
      AgentSessionScanner.lastTurnStartDate(of: running) == at(100),
      "got \(String(describing: AgentSessionScanner.lastTurnStartDate(of: running)))")

let compacted = write("compacted.jsonl", [
    Claude.prompt("Big job", at: 0), Claude.toolUse("c", at: 10), Claude.toolResult("c", at: 20),
    Claude.compactSummary(at: 50), Claude.answer(at: 80),
])
check("control: claude's compaction summary mid-turn is not the turn's opener",
      AgentSessionScanner.lastTurnDurationSeconds(of: compacted) == 80
        && AgentSessionScanner.lastTurnStartDate(of: compacted) == at(0),
      "got \(AgentSessionScanner.lastTurnDurationSeconds(of: compacted))")

let stopped = write("stopped.jsonl", [
    Claude.prompt("Start something", at: 0), Claude.toolUse("s", at: 5), Claude.interrupted(at: 10),
])
check("control: claude's interrupt marker is not a turn's opener",
      AgentSessionScanner.lastTurnStartDate(of: stopped) == at(0),
      "got \(String(describing: AgentSessionScanner.lastTurnStartDate(of: stopped)))")

// A wait on the user inside a long turn: left out, as the live clock left
// it out.
let farQuestion = write("far-question.jsonl", [Claude.prompt("Ask me first", at: 0)]
                        + Claude.toolRun(bytes: 5 * megabyte, from: 1, to: 150, tag: "fq")
                        + [Claude.toolUse("ask", name: "AskUserQuestion", at: 200),
                           Claude.toolResult("ask", at: 500), Claude.answer(at: 1_000)])
check("a wait on a question inside a long turn is still left out (1,000 s − 300 s)",
      AgentSessionScanner.lastTurnDurationSeconds(of: farQuestion) == 700,
      "got \(AgentSessionScanner.lastTurnDurationSeconds(of: farQuestion))")

let recorded = write("recorded.jsonl", [
    Claude.prompt("Terminal turn", at: 0), Claude.answer(at: 30),
    json(["type": "system", "subtype": "turn_duration", "durationMs": 25_000, "isSidechain": false,
          "timestamp": stamp(31)]),
])
check("control: claude's own turn_duration record, newest, is used as recorded",
      AgentSessionScanner.lastTurnDurationSeconds(of: recorded) == 25,
      "got \(AgentSessionScanner.lastTurnDurationSeconds(of: recorded))")

let noTurn = write("no-turn.jsonl", [Claude.answer(at: 5)] + Claude.requestRecords("n", bytes: 1_000))
check("control: a file with no finished turn answers 0 and no start",
      AgentSessionScanner.lastTurnDurationSeconds(of: noTurn) == 0
        && AgentSessionScanner.lastTurnStartDate(of: noTurn) == nil)

// MARK: - Codex

print("\n2. Codex — the newest finished turn's own duration_ms")

enum Codex {
    static func taskStarted(_ turn: String, at start: Int) -> String {
        json(["timestamp": formatter.string(from: Date(timeIntervalSince1970: TimeInterval(start))),
              "type": "event_msg",
              "payload": ["type": "task_started", "turn_id": turn, "started_at": start,
                          "model_context_window": 258_400, "collaboration_mode_kind": "default"]])
    }
    static func taskComplete(_ turn: String, started: Int, ms: Int) -> String {
        json(["timestamp": formatter.string(from: Date(timeIntervalSince1970: TimeInterval(started + ms / 1000))),
              "type": "event_msg",
              "payload": ["type": "task_complete", "turn_id": turn, "last_agent_message": "OK",
                          "started_at": started, "completed_at": started + ms / 1000, "duration_ms": ms]])
    }
    static func user(_ text: String) -> String {
        json(["timestamp": formatter.string(from: t0), "type": "response_item",
              "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]])
    }
}

let codexClosed = write("rollout-closed.jsonl", [
    Codex.taskStarted("t1", at: 1_790_000_000), Codex.user("one"),
    Codex.taskComplete("t1", started: 1_790_000_000, ms: 42_500),
])
check("control: a finished turn's own duration_ms",
      CodexSessionScanner.latestTurn(of: codexClosed)?.seconds == 42.5,
      "got \(String(describing: CodexSessionScanner.latestTurn(of: codexClosed)))")
let codexOpen = write("rollout-open.jsonl", [
    Codex.taskStarted("t1", at: 1_790_000_000), Codex.user("one"),
    Codex.taskComplete("t1", started: 1_790_000_000, ms: 42_500),
    Codex.taskStarted("t2", at: 1_790_000_100), Codex.user("two"),
])
let codexOpenTurn = CodexSessionScanner.latestTurn(of: codexOpen)
check("with a newer turn open (running, or cut off), the clock still rests on the finished one",
      codexOpenTurn?.seconds == 42.5, "got \(String(describing: codexOpenTurn))")
check("…while the open turn stays open, started at its own start",
      codexOpenTurn?.open == true && codexOpenTurn?.startedAt == Date(timeIntervalSince1970: 1_790_000_100),
      "got \(String(describing: codexOpenTurn))")

// MARK: - Kimi

print("\n3. Kimi Code — the newest finished turn, a background task's report included")

/// Kimi's turn markers as Kimi Code 2.7 writes them, and — the `early…`
/// ones — as an earlier Kimi Code wrote them, with no prompt id on any
/// prompt and no `prompt.completed`.
enum Kimi {
    /// The id kimi gives a finished task's notification, and the turn it
    /// opens on it.
    static func notification(_ task: String = "bash-example") -> String { "task:\(task):completed" }

    static func turnPrompt(_ id: String, turn: Int = 0, time: Int) -> String {
        json(["type": "turn.prompt", "agentId": "main", "input": [["type": "text", "text": "a question"]],
              "origin": ["kind": "user"], "promptId": id, "turnId": turn, "trigger": "normal", "time": time])
    }
    /// The turn kimi opens by itself on a finished task's notification:
    /// its origin names the task, and its prompt id is the notification's.
    static func taskPrompt(_ task: String = "bash-example", turn: Int = 1, time: Int) -> String {
        var record = earlyTaskRecord(task, time: time)
        record["promptId"] = notification(task)
        record["turnId"] = turn
        record["trigger"] = "notify"
        return json(record)
    }
    static func earlyTurnPrompt(time: Int) -> String {
        json(["type": "turn.prompt", "agentId": "main", "input": [["type": "text", "text": "a question"]],
              "origin": ["kind": "user"], "time": time])
    }
    static func earlyTaskPrompt(time: Int) -> String { json(earlyTaskRecord("bash-example", time: time)) }
    private static func earlyTaskRecord(_ task: String, time: Int) -> [String: Any] {
        let notice = "<notification id=\"\(notification(task))\" category=\"task\" type=\"task.completed\" "
            + "source_kind=\"background_task\" source_id=\"\(task)\">\nTitle: Background process completed\n"
            + "Severity: info\nWall time: 23.5 seconds\nSleep then write a file completed.\n</notification>"
        return ["type": "turn.prompt", "agentId": "main", "input": [["type": "text", "text": notice]],
                "origin": ["kind": "task", "taskId": task, "status": "completed",
                           "notificationId": notification(task)],
                "time": time]
    }
    static func taskTerminated(_ task: String = "bash-example", time: Int) -> String {
        json(["type": "task.terminated", "agentId": "main",
              "info": ["taskId": task, "description": "Sleep then write a file", "status": "completed",
                       "detached": true, "kind": "process", "exitCode": 0],
              "time": time])
    }
    static func turnEnded(turn: Int, ms: Int, time: Int) -> String {
        json(["type": "turn.ended", "agentId": "main", "turnId": turn, "reason": "completed",
              "durationMs": ms, "time": time])
    }
    static func promptCompleted(_ id: String, time: Int) -> String {
        json(["type": "prompt.completed", "agentId": "main", "promptId": id, "reason": "completed",
              "finishedAt": formatter.string(from: Date(timeIntervalSince1970: TimeInterval(time) / 1000)),
              "time": time])
    }
    /// A tool's result in the record, `bytes` long: what a turn's work puts
    /// between its prompt and its end.
    static func toolResult(bytes: Int, time: Int) -> String {
        json(["type": "context.append_loop_event", "agentId": "main", "time": time,
              "event": ["type": "tool.result", "toolCallId": "call-example",
                        "result": ["output": String(repeating: "x", count: bytes)]]])
    }
}

let base = 1_790_000_000_000
func kimiTime(_ ms: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(base + ms) / 1000) }
func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 0.001 } == true }

let kimiClosed = write("kimi-closed.jsonl", [
    Kimi.turnPrompt("p1", time: base), Kimi.turnEnded(turn: 0, ms: 75_867, time: base + 75_867),
    Kimi.promptCompleted("p1", time: base + 75_868),
])
check("control: a finished turn's own durationMs",
      KimiSessionScanner.latestTurn(of: kimiClosed)?.seconds == 75.867,
      "got \(String(describing: KimiSessionScanner.latestTurn(of: kimiClosed)))")
let kimiOpen = write("kimi-open.jsonl", [
    Kimi.turnPrompt("p1", time: base), Kimi.turnEnded(turn: 0, ms: 75_867, time: base + 75_867),
    Kimi.promptCompleted("p1", time: base + 75_868), Kimi.turnPrompt("p2", turn: 1, time: base + 200_000),
])
let kimiOpenTurn = KimiSessionScanner.latestTurn(of: kimiOpen)
check("with a newer turn open, the clock still rests on the finished one",
      kimiOpenTurn?.seconds == 75.867 && kimiOpenTurn?.open == true,
      "got \(String(describing: kimiOpenTurn))")

// A task turn as Kimi Code 2.7 records it: the user's turn ends, the task
// ends, kimi opens a turn on its notification — a prompt with an id of its
// own, whose origin is the task — and reports.
let kimiTaskLines = [
    Kimi.turnPrompt("p1", time: base), Kimi.turnEnded(turn: 0, ms: 75_867, time: base + 75_867),
    Kimi.promptCompleted("p1", time: base + 75_868), Kimi.taskTerminated(time: base + 99_500),
    Kimi.taskPrompt(time: base + 99_502),
]
let kimiTaskEnd = [Kimi.turnEnded(turn: 1, ms: 27_165, time: base + 126_667),
                   Kimi.promptCompleted(Kimi.notification(), time: base + 126_668)]
let kimiTaskTurn = KimiSessionScanner.latestTurn(of: write("kimi-task.jsonl", kimiTaskLines + kimiTaskEnd))
check("a background task's report belongs to the turn that started the task (126.667 s, not 27.165 s)",
      near(kimiTaskTurn?.seconds, 126.667), "got \(String(describing: kimiTaskTurn))")
check("…the turn started at the user's message, and is over",
      kimiTaskTurn?.startedAt == kimiTime(0) && kimiTaskTurn?.open == false,
      "got \(String(describing: kimiTaskTurn))")

let kimiReporting = KimiSessionScanner.latestTurn(of: write("kimi-reporting.jsonl", kimiTaskLines))
check("while kimi reports, the turn is open and still counted from the user's message",
      kimiReporting?.open == true && kimiReporting?.startedAt == kimiTime(0),
      "got \(String(describing: kimiReporting))")
check("…resting meanwhile on the length of the user's own turn",
      kimiReporting?.seconds == 75.867, "got \(String(describing: kimiReporting))")

let kimiTwoReports = KimiSessionScanner.latestTurn(of: write("kimi-two-reports.jsonl", kimiTaskLines + kimiTaskEnd + [
    Kimi.taskTerminated("bash-second", time: base + 300_000),
    Kimi.taskPrompt("bash-second", turn: 2, time: base + 300_002),
    Kimi.turnEnded(turn: 2, ms: 9_998, time: base + 310_000),
    Kimi.promptCompleted(Kimi.notification("bash-second"), time: base + 310_001),
]))
check("several reports: still one turn, from the user's message to the last report's end",
      near(kimiTwoReports?.seconds, 310), "got \(String(describing: kimiTwoReports))")

let kimiLaterTurn = KimiSessionScanner.latestTurn(of: write("kimi-later-turn.jsonl", [
    Kimi.turnPrompt("p0", time: base - 900_000), Kimi.turnEnded(turn: 0, ms: 5_000, time: base - 895_000),
    Kimi.promptCompleted("p0", time: base - 894_999),
] + kimiTaskLines + kimiTaskEnd))
check("a report is counted from the newest message of the user's, not an earlier one",
      near(kimiLaterTurn?.seconds, 126.667) && kimiLaterTurn?.startedAt == kimiTime(0),
      "got \(String(describing: kimiLaterTurn))")

let kimiAfterReport = KimiSessionScanner.latestTurn(of: write("kimi-after-report.jsonl", kimiTaskLines + kimiTaskEnd + [
    Kimi.turnPrompt("p2", turn: 2, time: base + 500_000), Kimi.turnEnded(turn: 2, ms: 4_250, time: base + 504_250),
    Kimi.promptCompleted("p2", time: base + 504_251),
]))
check("control: the user's next turn after a report is timed by its own durationMs",
      kimiAfterReport?.seconds == 4.25 && kimiAfterReport?.startedAt == kimiTime(500_000),
      "got \(String(describing: kimiAfterReport))")

// The same task turn in an earlier Kimi Code's record: no prompt carries
// an id, and no `prompt.completed` follows a turn's end.
let kimiEarly = KimiSessionScanner.latestTurn(of: write("kimi-early.jsonl", [
    Kimi.earlyTurnPrompt(time: base), Kimi.turnEnded(turn: 0, ms: 75_867, time: base + 75_867),
    Kimi.taskTerminated(time: base + 99_500), Kimi.earlyTaskPrompt(time: base + 99_502),
    Kimi.turnEnded(turn: 1, ms: 27_165, time: base + 126_667),
]))
check("an earlier Kimi Code's record of the same turn, with no prompt ids: the same 126.667 s",
      near(kimiEarly?.seconds, 126.667) && kimiEarly?.open == false,
      "got \(String(describing: kimiEarly))")

// A long turn: the user's message sits two megabytes of tool output behind
// the report, past the first window the reader looks in.
let kimiFar = KimiSessionScanner.latestTurn(of: write("kimi-far.jsonl", [Kimi.turnPrompt("p1", time: base)]
    + (0..<20).map { Kimi.toolResult(bytes: 100_000, time: base + 1_000 + $0) }
    + [Kimi.turnEnded(turn: 0, ms: 75_867, time: base + 75_867), Kimi.promptCompleted("p1", time: base + 75_868),
       Kimi.taskTerminated(time: base + 99_500), Kimi.taskPrompt(time: base + 99_502)] + kimiTaskEnd))
check("a report at the end of a long turn is still counted from the user's message two megabytes back",
      near(kimiFar?.seconds, 126.667) && kimiFar?.startedAt == kimiTime(0),
      "got \(String(describing: kimiFar))")

// MARK: - The session view

print("\n4. The session view reads each agent's figure when a session opens")

guard let view = try? String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8) else {
    print("  FAIL  cannot read AgentSessionView.swift")
    exit(1)
}
/// The text between two markers inside the history load.
func span(from start: String, to end: String) -> String {
    guard let load = view.range(of: "private func startHistoryLoad("),
          let from = view.range(of: start, range: load.upperBound..<view.endIndex),
          let to = view.range(of: end, range: from.upperBound..<view.endIndex) else { return "" }
    return String(view[from.lowerBound..<to.lowerBound])
}
let codexBranch = span(from: "if agentKey == \"codex\" {", to: "if agentKey == \"kimi\" {")
let kimiBranch = span(from: "if agentKey == \"kimi\" {", to: "if agentKey == \"agy\" {")
let claudeBranch = span(from: "guard agentKey == \"claude_code\" else {", to: "historyCache.store(")
check("a codex session opens on codex's own figure for its newest finished turn",
      codexBranch.contains("CodexSessionScanner.latestTurn(of: url)?.seconds"))
check("a kimi session likewise, on kimi's",
      kimiBranch.contains("KimiSessionScanner.latestTurn(of: url)?.seconds"))
check("control: a claude session reads claude's transcript",
      claudeBranch.contains("AgentSessionScanner.lastTurnDurationSeconds(of: url)"))

print("\n\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
