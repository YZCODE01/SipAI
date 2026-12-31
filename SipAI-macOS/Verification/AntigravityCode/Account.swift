// Account.swift — the part of section 8 that runs the app's OWN account code
// (AntigravityAccount.swift, compiled whole) against the real agy: asked
// whether it is signed in, told to sign in, told to sign out. The drain loop
// and the wait for a child's exit are the app's own too, extracted by run.sh;
// only what names the app's surroundings is stood in for here. Run via
// ./run.sh, with main.swift.

import Foundation

// MARK: - Stand-ins for the app's surroundings

/// The verdict the account's question answers in. The real type sits in
/// PlanUsage.swift, which this harness does not compile.
enum PlanAccountKind: Equatable {
    case plan(name: String?)
    case apiKey
    case signedOut
    case unknown
}

/// The login shell's capture is the app's; here the child's environment is
/// the harness's own (`AgentRunner.harnessEnvironment`, in run.sh's extract).
extension ShellEnvironment {
    static func prepare() async {}
}

// MARK: - The real agy, behind the sandbox

/// A program the account's code can start as it starts agy: `agy`, inside the
/// sandbox section 8 runs every agy in, with its telemetry off.
func sandboxedAgy(binary: String, port: Int) -> String {
    let folder = liveRoot.appendingPathComponent("account-\(UUID().uuidString.prefix(8))")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let profile = folder.appendingPathComponent("agy.sb").path
    try? sandboxProfile(port: port).write(toFile: profile, atomically: true, encoding: .utf8)
    let wrapper = folder.appendingPathComponent("agy").path
    let script = "#!/bin/sh\nexec /usr/bin/sandbox-exec -f '\(profile)' '\(binary)' \"$@\" --disable-telemetry\n"
    fm.createFile(atPath: wrapper, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
    return wrapper
}

/// A home with no sign-in in it, and agy's updater told it has just checked.
func bareHome(_ name: String) -> String {
    let home = liveRoot.appendingPathComponent(name).path
    try? fm.createDirectory(atPath: home + "/.gemini/antigravity-cli", withIntermediateDirectories: true)
    try? fm.createDirectory(atPath: home + "/tmp", withIntermediateDirectories: true)
    fm.createFile(atPath: home + "/.gemini/antigravity-cli/last_check.timestamp", contents: Data())
    return home
}

/// The app's own account code against the real agy. `signedInHome` is the home
/// the section's turns ran in, signed in the one way a harness can be: an API
/// key pointed at the stand-in.
@MainActor
func accountAsTheAppRunsIt(binary: String, signedInHome: String) async {
    guard let standIn = startStandIn([["text": "unused"]]) else {
        return check("the stand-in starts", false)
    }
    defer { standIn.stop() }
    let agy = sandboxedAgy(binary: binary, port: standIn.port)

    // Signed in or not — `AntigravityAccount.probe`, as the app asks at launch.
    AgentRunner.harnessEnvironment = agyEnvironment(home: signedInHome, port: standIn.port)
    let listed = await AntigravityAccount.probe(binary: agy, scratchDirectory: URL(fileURLWithPath: signedInHome))
    check("the app's own question, asked of the real agy signed in: a plan with no name — what lists it",
          listed == .plan(name: nil), "\(listed)")

    // Before the first message: while the chips have nothing from agy, the
    // same question reads agy's models from a conversation agy keeps,
    // resumed with nothing sent and closed (`readOptionsIfNeverAnswered`).
    // agy rewrites a conversation's row in its index when a process that
    // resumed it exits without closing it — its status blanked, the time of
    // its last message gone. On this route a listing alone leaves rows so
    // too, and a turn puts them back: so a turn first, and the read must
    // then leave the row exactly as the turn did.
    if let id = firstConversation, let work = firstWork, let again = startStandIn([["text": "Once more"]]) {
        _ = await runTurn(AntigravityAcpTurn(text: "Once more", options: options(), agentName: "Antigravity CLI",
                                             clientVersion: "test"),
                          host: Host(cwd: work, sessionId: id), binary: binary, home: signedInHome, port: again.port)
        again.stop()
    }
    let rowsBefore = AntigravitySummaries.read() ?? []
    let bytesBefore = Dictionary(uniqueKeysWithValues: rowsBefore.map { ($0.id, conversationBytes(home: signedInHome, id: $0.id)) })
    AntigravityCatalog.shared.forget()
    // The question's own folder, apart from every conversation's: agy's log
    // says which folder each resume named.
    let scratch = liveRoot.appendingPathComponent("account-scratch-\(UUID().uuidString.prefix(8))")
    try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
    let logsBefore = agyLogs(inHome: signedInHome)
    let again = await AntigravityAccount.probe(binary: agy, scratchDirectory: scratch)
    let kept = AntigravityCatalog.shared.state
    check("before the first message the app's question reads agy's models, its default and the level it opens"
            + " at, from a conversation agy keeps",
          again == .plan(name: nil) && !kept.models.isEmpty && kept.defaultModel != nil
            && kept.defaultLevel(forPick: nil) != nil, "\(again) \(kept)")
    let rowsAfter = AntigravitySummaries.read() ?? []
    let bytesAfter = Dictionary(uniqueKeysWithValues: rowsAfter.map { ($0.id, conversationBytes(home: signedInHome, id: $0.id)) })
    check("…resumed with nothing sent: every conversation's files as they were",
          !rowsBefore.isEmpty && bytesAfter == bytesBefore && bytesBefore.values.allSatisfy { !$0.isEmpty },
          "files changed: \(bytesAfter.filter { bytesBefore[$0.key] != $0.value }.keys.map { $0.prefix(8) })")
    let longAgo = Date(timeIntervalSince1970: 0)
    check("…and closed: every conversation's row in agy's index as the last turn left it, idle with its last"
            + " message's time",
          rowsAfter == rowsBefore && !rowsBefore.isEmpty
            && rowsBefore.allSatisfy { $0.status == "CASCADE_RUN_STATUS_IDLE" && ($0.lastUserInput ?? longAgo) > longAgo },
          "before \(rowsBefore.map { "\($0.id.prefix(8)) \($0.status) \(String(describing: $0.lastUserInput))" }) "
            + "after \(rowsAfter.map { "\($0.id.prefix(8)) \($0.status) \(String(describing: $0.lastUserInput))" })")
    // agy reads the folder a session names as it opens it — its skills, its
    // plugins — and a kept conversation's own folder may be one macOS asks
    // the user about before any program reads it. So the read names the
    // folder the question runs in; agy answers its options whichever folder
    // is named, and leaves the conversation filed where it was.
    let named = resumedFolders(inHome: signedInHome, logs: agyLogs(inHome: signedInHome).subtracting(logsBefore))
    check("…and resumed from the folder the question runs in, never the conversation's own, which agy would"
            + " then read (agy's own log names the folder each resume named)",
          !named.isEmpty && named.allSatisfy { $0 == scratch.path }, "named \(named), the question's \(scratch.path)")
    let empty = bareHome("account-empty-home")
    try? "{\"modelProvider\": \"gemini\"}".write(toFile: empty + "/.gemini/antigravity-cli/settings.json",
                                                atomically: true, encoding: .utf8)
    AntigravityCatalog.shared.forget()
    AgentRunner.harnessEnvironment = agyEnvironment(home: empty, port: standIn.port)
    let emptyAnswer = await AntigravityAccount.probe(binary: agy, scratchDirectory: URL(fileURLWithPath: empty))
    let made = conversationFiles(inHome: empty).filter { $0.hasPrefix("conversations/") }
    check("…and where agy keeps no conversation yet, none is opened: the chips wait for the first message",
          emptyAnswer == .plan(name: nil) && AntigravityCatalog.shared.state.models.isEmpty && made.isEmpty,
          "\(emptyAnswer) \(AntigravityCatalog.shared.state.models.map(\.value)) made \(made.sorted())")
    AgentRunner.harnessEnvironment = agyEnvironment(home: signedInHome, port: standIn.port)
    _ = await AntigravityAccount.probe(binary: agy, scratchDirectory: URL(fileURLWithPath: signedInHome))

    let bare = bareHome("account-bare-home")
    var signedOutEnvironment = agyEnvironment(home: bare, port: standIn.port)
    signedOutEnvironment["GEMINI_API_KEY"] = nil
    AgentRunner.harnessEnvironment = signedOutEnvironment
    let refused = await AntigravityAccount.probe(binary: agy, scratchDirectory: URL(fileURLWithPath: bare))
    // Believed only while this Mac has a network path: without one the
    // question says nothing, which is the rule, not a failure of it.
    check("…and with no sign-in: signed out — or nothing, on a Mac with no network path — never a plan",
          refused == .signedOut || refused == .unknown, "\(refused)")
    print("        (answered \(refused == .signedOut ? "signed out: this Mac has a network path" : "nothing: no network path"))")

    // Sign in — `AntigravityAccount.signIn`. The sandbox refuses the browser,
    // so agy answers in its own words, which are what the card shows.
    var handed: Process?
    let words = await AntigravityAccount.signIn(
        binary: agy, methodId: AntigravityAccount.googleMethodId, directory: URL(fileURLWithPath: bare),
        ceiling: 20, onSpawn: { handed = $0 })
    check("the app's own sign-in reaches agy: where the browser cannot open, the card gets agy's words",
          words?.contains("couldn't open a web browser") == true, words ?? "nil")
    check("…and the caller was handed the process — what Cancel ends", handed != nil)

    // Cancel while agy waits for the browser: a stand-in `open` lets agy
    // believe a page opened, nobody finishes there, and the process the
    // caller was handed is ended — the request with it.
    let shim = bare + "/shim-bin"
    try? fm.createDirectory(atPath: shim, withIntermediateDirectories: true)
    fm.createFile(atPath: shim + "/open", contents: Data("#!/bin/sh\nexit 0\n".utf8),
                  attributes: [.posixPermissions: 0o755])
    var waiting = signedOutEnvironment
    waiting["PATH"] = shim + ":" + (signedOutEnvironment["PATH"] ?? "")
    AgentRunner.harnessEnvironment = waiting
    let started = Date()
    let cancelled = await AntigravityAccount.signIn(
        binary: agy, methodId: AntigravityAccount.googleMethodId, directory: URL(fileURLWithPath: bare),
        ceiling: 60, onSpawn: { process in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { process.terminate() }
        })
    let took = Date().timeIntervalSince(started)
    check("a sign-in waiting on the browser ends when its process is ended — Cancel — well inside its bound",
          cancelled != nil && took < 20, "\(String(format: "%.1f", took)) s, \(cancelled ?? "nil")")

    // Sign out — `AntigravityAccount.signOut`.
    AgentRunner.harnessEnvironment = signedOutEnvironment
    let signOutWords = await AntigravityAccount.signOut(binary: agy, directory: URL(fileURLWithPath: bare))
    check("the app's own sign-out is answered by agy: nothing to show", signOutWords == nil, signOutWords ?? "nil")
}

/// One conversation's own files, byte for byte: its database, its transcript
/// and its title.
func conversationBytes(home: String, id: String) -> [String: Data] {
    let folder = home + "/.gemini/antigravity-cli/"
    var bytes: [String: Data] = [:]
    for relative in ["conversations/\(id).db", "brain/\(id)/.system_generated/logs/transcript_full.jsonl",
                     "annotations/\(id).pbtxt"] {
        if let data = fm.contents(atPath: folder + relative) { bytes[relative] = data }
    }
    return bytes
}

/// agy's own log files in a home, by name: one per process.
func agyLogs(inHome home: String) -> Set<String> {
    Set((try? fm.contentsOfDirectory(atPath: home + "/.gemini/antigravity-cli/log")) ?? [])
}

/// The folder each resume in those logs named, as agy itself wrote it down
/// ("Loading/Resuming session: <id>, cwd: <folder>").
func resumedFolders(inHome home: String, logs: Set<String>) -> [String] {
    logs.sorted().flatMap { name -> [String] in
        let path = home + "/.gemini/antigravity-cli/log/" + name
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.components(separatedBy: "\n").compactMap { line -> String? in
            guard line.contains("Loading/Resuming session:"), let at = line.range(of: ", cwd: ") else { return nil }
            return String(line[at.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
    }
}

/// What a conversation is on disk, under agy's folder: everything but its logs,
/// its cache and the plugins it ships.
func conversationFiles(inHome home: String) -> Set<String> {
    let folder = home + "/.gemini/antigravity-cli"
    var found = Set<String>()
    guard let walker = fm.enumerator(atPath: folder) else { return found }
    for case let relative as String in walker {
        if ["log/", "cache/", "builtin/", "updater/", "implicit/"].contains(where: relative.hasPrefix) { continue }
        var isFolder: ObjCBool = false
        if fm.fileExists(atPath: folder + "/" + relative, isDirectory: &isFolder), !isFolder.boolValue {
            found.insert(relative)
        }
    }
    return found
}

/// agy's sign-out and the conversations on disk: the sign-out alert says they
/// stay. Asked in the home the section's turns ran in, after the last of them
/// — on the one route a harness can sign in through; what a Google sign-in's
/// sign-out removes is agy's own word.
@MainActor
func signOutLeavesConversations(binary: String, signedInHome: String) async {
    guard let standIn = startStandIn([["text": "unused"]]) else {
        return check("the stand-in starts", false)
    }
    defer { standIn.stop() }
    let agy = sandboxedAgy(binary: binary, port: standIn.port)
    let before = conversationFiles(inHome: signedInHome)
    let transcripts = before.filter { $0.hasSuffix("transcript_full.jsonl") }
    AgentRunner.harnessEnvironment = agyEnvironment(home: signedInHome, port: standIn.port)
    let words = await AntigravityAccount.signOut(binary: agy, directory: URL(fileURLWithPath: signedInHome))
    let gone = before.subtracting(conversationFiles(inHome: signedInHome))
    check("agy's sign-out removes none of the conversations' files: the alert says the sessions stay on disk",
          words == nil && !transcripts.isEmpty && gone.isEmpty,
          "\(before.count) file(s), \(transcripts.count) transcript(s), gone: \(gone.sorted().prefix(4)), \(words ?? "answered")")
}
