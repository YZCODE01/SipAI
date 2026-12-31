// KimiSettledTools.swift
// The tools a Kimi session offers its model, given back after a Chat only
// message.
//
// A Kimi from 2.9 fixes a session's list of tools at the first request it
// makes there. It records the list (`tools.settled`), reads the newest such
// record back whenever the session is opened, and never makes a list of its
// own again. A list made while a Chat only message has the tools switched
// off (`KimiToolPolicy`) therefore holds the web lookups alone, and every
// later message — in any mode, in SipAI and in Kimi's own terminal — is
// offered no other tool. It happens to a session begun on an older Kimi,
// which has no such record yet, and to a new one whose tools are off before
// Kimi has made the list.
//
// Kimi records beside it every tool the session started with, whatever is
// switched off (`tool_select.initialized`). One `tools.settled` record made
// from that, appended in Kimi's own shape, gives the session every tool
// back, each as Kimi recorded it there. Kimi words a few tools by what else
// is switched on — `Bash` and `Agent` say whether work can run in the
// background — so a record Kimi made while the tools were off carries that
// wording, and Kimi tells the model the current one itself.
//
// Kimi's own undo cuts a session's record back to an earlier turn, and a
// list appended after that turn goes with what the undo cuts: the list made
// with the tools off is then the newest again, though not the last in the
// file. So an undo after the newest list is a reason to give the tools back
// once more.

import Foundation

enum KimiSettledTools {
    private static let settledRecord = "tools.settled"
    private static let initialRecord = "tool_select.initialized"
    private static let undoRecord = "context.undo"

    /// One session at a time: a turn's end and the message after it can both
    /// ask for the same one, and the second then finds the list given back.
    private static let queue = DispatchQueue(label: "sipai.kimi.settled-tools", qos: .userInitiated)

    /// Give a session's tools back if a Chat only message left it without
    /// them. Off the main actor: the session's whole record is read.
    static func giveBack(sessionId: String) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                if let dir = KimiSessionScanner.sessionDirectory(forId: sessionId) {
                    giveBack(wire: KimiSessionScanner.wireFile(inSessionDir: dir))
                }
                done.resume()
            }
        }
    }

    /// Append the record, when one is owed. One `O_APPEND` write of one
    /// whole line — the shape that is safe beside another writer. False when
    /// nothing was owed or the file could not be written.
    @discardableResult
    static func giveBack(wire: URL, now: Date = Date()) -> Bool {
        let (line, endsInNewline) = owedLine(wire: wire, now: now)
        guard let line else { return false }
        let fd = open(wire.path, O_WRONLY | O_APPEND)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        // A file cut off mid-record: the line must not join the fragment.
        let bytes = Array(((endsInNewline ? "" : "\n") + line + "\n").utf8)
        return bytes.withUnsafeBytes { raw in
            raw.baseAddress.map { write(fd, $0, raw.count) == raw.count } ?? false
        }
    }

    /// The line a wire is owed: its newest list names nothing but what Chat
    /// only keeps, and its record of the tools it started with names more.
    /// Owed once more after an undo of kimi's own in a record that ever held
    /// such a list: the undo may have cut the list given back, and a second
    /// one changes nothing where it did not. nil otherwise — and for a wire
    /// with no list, which the next message makes with the tools on.
    private static func owedLine(wire: URL, now: Date) -> (line: String?, endsInNewline: Bool) {
        var initial: Data?
        // Whether the newest list is short (nil: none, or one that cannot be
        // read), whether any was, and whether kimi undid turns since.
        var newestIsShort: Bool?, hadShortList = false, undoneSince = false
        // Kimi opens every record with its type.
        let opensSettled = Data("{\"type\":\"\(settledRecord)\"".utf8)
        let opensInitial = Data("{\"type\":\"\(initialRecord)\"".utf8)
        let opensUndo = Data("{\"type\":\"\(undoRecord)\"".utf8)
        let endsInNewline = eachLine(of: wire) { line in
            if line.starts(with: opensSettled) {
                newestIsShort = tools(inRecord: Data(line), type: settledRecord)
                    .map { $0.allSatisfy { KimiToolPolicy.chatOnlyKeeps.contains($0.name) } }
                if newestIsShort == true { hadShortList = true }
                undoneSince = false
            } else if line.starts(with: opensInitial) {
                initial = Data(line)
            } else if line.starts(with: opensUndo) {
                undoneSince = true
            }
        }
        guard let newestIsShort, newestIsShort || (hadShortList && undoneSince),
              let initial,
              let started = tools(inRecord: initial, type: initialRecord),
              started.contains(where: { !KimiToolPolicy.chatOnlyKeeps.contains($0.name) })
        else { return (nil, endsInNewline) }
        return (line(tools: started, now: now), endsInNewline)
    }

    /// Kimi's record of `tools`: the record's own keys in Kimi's order, each
    /// tool's sorted — Kimi reads a tool by its keys' names.
    private static func line(tools: [Tool], now: Date) -> String? {
        let list = tools.map { tool -> [String: Any] in
            var entry: [String: Any] = ["name": tool.name, "description": tool.description,
                                        "parameters": tool.parameters]
            // A tool the model loads by name keeps Kimi's mark for it.
            if tool.isDeferred { entry["deferred"] = true }
            return entry
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: list, options: [.withoutEscapingSlashes, .sortedKeys])
        else { return nil }
        let millis = Int64((now.timeIntervalSince1970 * 1000).rounded())
        let written = String(decoding: data, as: UTF8.self)
        return "{\"type\":\"\(settledRecord)\",\"agentId\":\"main\",\"tools\":\(written),\"time\":\(millis)}"
    }

    private struct Tool {
        let name: String
        let description: String
        let parameters: [String: Any]
        let isDeferred: Bool
    }

    /// The tools of one record of this type; nil when it is another record,
    /// or holds a tool in a shape that could not be given back whole.
    private static func tools(inRecord line: Data, type: String) -> [Tool]? {
        guard let record = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              record["type"] as? String == type,
              let entries = record["tools"] as? [[String: Any]]
        else { return nil }
        let tools = entries.compactMap { entry -> Tool? in
            guard let name = entry["name"] as? String, !name.isEmpty,
                  let description = entry["description"] as? String,
                  let parameters = entry["parameters"] as? [String: Any]
            else { return nil }
            return Tool(name: name, description: description, parameters: parameters,
                        isDeferred: entry["disclosure"] as? String == "deferred")
        }
        return tools.count == entries.count ? tools : nil
    }

    /// Every whole line of the file, read in pieces: a long session's record
    /// is tens of megabytes, and this runs before its every turn. Answers
    /// whether the file ends in a newline.
    private static func eachLine(of url: URL, _ body: (Data) -> Void) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        let newline = Data([0x0A])
        var rest = Data()
        while let piece = try? handle.read(upToCount: 1 << 20), !piece.isEmpty {
            rest.append(piece)
            var start = rest.startIndex
            while let found = rest.range(of: newline, in: start..<rest.endIndex) {
                body(rest[start..<found.lowerBound])
                start = found.upperBound
            }
            rest = Data(rest[start...])
        }
        return rest.isEmpty
    }
}
