// AntigravityAccount.swift
// The Antigravity CLI's (`agy`) account, as agy itself answers it: whether it
// is signed in, and its own sign-in and sign-out.
//
// agy keeps its sign-in in the macOS Keychain and writes no file that says
// so; SipAI reads neither. So the question goes to agy: its ACP server
// answers `session/list` with the conversations when it is signed in, and
// refuses it with ACP's "authentication required" error (-32000) when it is
// not. The request lists: it changes and creates no conversation and asks no
// model — agy itself records the listing in its own bookkeeping, as every
// listing of its own does. While SipAI has never had agy's answer about the
// models it offers, the same process also opens one listed conversation
// with nothing sent — from the folder the question runs in, never the
// conversation's own, which agy would then read — reads that answer, and
// closes it (`readOptionsIfNeverAnswered`). Each ask is an `agy acp`
// process, so it is made when agy is first found and when Settings → Agent
// Initialization opens, never on the sidebar's five-second tick
// (`PlanAccountDetector.answersOnlyThroughProbe`).
//
// Offline, a sign-in agy cannot refresh reads exactly as no sign-in, so a
// sign-out is believed only while the Mac has a network path
// (`AntigravityAccount.believed`).
//
// The answer says signed in, not on which account — a Google plan, a
// business account and an API key list alike — so the verdict is a plan
// with no name: what lists the agent. agy's usage read is what tells a plan
// from a key (`AntigravityUsage`), and it asks this question first.
//
// Signing in and out are agy's own requests over the same front end:
// `authenticate` with its browser method, which makes agy open its own
// sign-in page in the browser — served on this Mac — which goes on to
// Google's and takes the answer back there; agy answers once the user has
// finished, or refuses in its own words — and `logout`. The rules are
// `AntigravityAccount`'s in AntigravityAcp.swift (Foundation only); this is
// the process.

import Foundation
import Network

extension AntigravityAccount {
    /// Ask the installed agy, in the environment every agy turn gets, from a
    /// folder under the system temp root.
    @MainActor
    static func probe(binary: String, scratchDirectory: URL) async -> PlanAccountKind {
        var verdict = await conversation(binary: binary, directory: scratchDirectory) { acp -> Verdict in
            do {
                let listed = try await acp.listSessions(timeout: ceiling)
                let verdict = Self.verdict(answer: listed, refusal: nil)
                if verdict == .signedIn, let listed {
                    await readOptionsIfNeverAnswered(acp, listed: listed, from: scratchDirectory)
                }
                return verdict
            } catch let failure as JSONRPCLinePeer.Failure {
                return Self.verdict(answer: nil, refusal: failure)
            } catch {
                return .unknown
            }
        } ?? .unknown
        if verdict == .signedOut {
            verdict = believed(verdict, networkAvailable: await networkAvailable())
        }
        switch verdict {
        case .signedIn: return .plan(name: nil)
        case .signedOut: return .signedOut
        case .unknown: return .unknown
        }
    }

    /// Sign agy in with its browser method (`googleMethodId`). nil once agy
    /// says it is done; otherwise what
    /// the card shows — agy's own words where it gave some. `onSpawn` hands
    /// the caller the process: Cancel ends it, and the request with it.
    @MainActor
    static func signIn(binary: String, methodId: String, directory: URL, ceiling: TimeInterval,
                       onSpawn: @escaping (Process) -> Void) async -> String? {
        let words = await conversation(binary: binary, directory: directory, onSpawn: onSpawn) { acp -> String? in
            do {
                _ = try await acp.authenticate(methodId: methodId, timeout: ceiling)
                return nil
            } catch let failure as JSONRPCLinePeer.Failure {
                return refusalWords(failure) ?? signInDidNotComplete
            } catch {
                return signInDidNotComplete
            }
        }
        return words ?? signInDidNotComplete
    }

    /// Sign agy out. nil once agy says it is done; otherwise its words.
    @MainActor
    static func signOut(binary: String, directory: URL) async -> String? {
        let words = await conversation(binary: binary, directory: directory) { acp -> String? in
            do {
                _ = try await acp.logout(timeout: ceiling)
                return nil
            } catch let failure as JSONRPCLinePeer.Failure {
                return refusalWords(failure) ?? didNotAnswer
            } catch {
                return didNotAnswer
            }
        }
        return words ?? didNotAnswer
    }

    /// What agy offers this account — its models, the model and level a
    /// session opens at, its modes — read once, while SipAI has never had
    /// agy's answer: agy states them in a session's own answer and in no
    /// file, so until then the chips have nothing to name. Read from a
    /// conversation agy already keeps, resumed with nothing sent: agy keeps
    /// no model or level from one process to the next, so its answer states
    /// agy's own defaults whichever conversation it is. The resume names
    /// `folder` — the folder this question runs in — and never the
    /// conversation's own: agy reads the folder a session names as it opens
    /// it (its skills, its plugins), and a kept conversation's may be one
    /// macOS asks the user about before a program reads it, which would put
    /// that question on screen as SipAI starts. agy answers its options
    /// whichever folder is named and leaves the conversation filed where it
    /// was. Then closed — left open, agy rewrites the conversation's row in
    /// its index as it exits (its status blanked, the time of the last
    /// message gone), where closed it leaves the row and the files as they
    /// were. None is opened when agy keeps no conversation yet: a new one
    /// left without a message stays in agy's store as an empty conversation.
    @MainActor
    private static func readOptionsIfNeverAnswered(_ acp: AcpClient, listed: [String: Any], from folder: URL) async {
        // Two asks can overlap (the launch's, the Guide's): one reads.
        guard AntigravityCatalog.shared.state.models.isEmpty, !readingOptions else { return }
        readingOptions = true
        defer { readingOptions = false }
        let kept = conversationsToRead(in: listed, isOpenElsewhere: AntigravityStore.isOpenElsewhere(id:))
        for id in kept.prefix(optionReadTries) {
            let answer = try? await acp.resumeSession(id, cwd: folder.path, timeout: ceiling)
            _ = try? await acp.closeSession(id, timeout: ceiling)
            if let answer {
                AntigravityCatalog.shared.learn(answer: answer, opening: true)
                return
            }
        }
    }

    @MainActor private static var readingOptions = false

    private static var signInDidNotComplete: String {
        String(localized: "The sign-in did not complete.",
               comment: "Agent Guide: the tool's login exited without signing in and printed nothing")
    }

    private static var didNotAnswer: String {
        String(localized: "The tool did not answer.",
               comment: "Agent Guide: a request to the tool's own server got no answer inside the ceiling")
    }

    /// One `agy acp` in `directory`, in the environment every agy turn gets,
    /// with `initialize` answered: the body is run, then the conversation is
    /// closed — its input closed, and agy stopped if it lingers. nil when
    /// agy did not start or did not answer `initialize`. The account's
    /// questions ride it, and a branch (`AntigravitySessionFork.fork`).
    @MainActor
    static func conversation<T>(
        binary: String, directory: URL, onSpawn: ((Process) -> Void)? = nil,
        _ body: (AcpClient) async -> T
    ) async -> T? {
        await ShellEnvironment.prepare()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["acp"]
        process.currentDirectoryURL = directory
        process.environment = AgentRunner.buildEnvironment()
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        onSpawn?(process)

        let writeFD = dup(input.fileHandleForWriting.fileDescriptor)
        try? input.fileHandleForWriting.close()
        let peer = JSONRPCLinePeer(label: "sipai.agy-account", writing: writeFD,
                                   deliver: JSONRPCLinePeer.deliverOnMainQueue)
        // The read handle is kept until the end of the stream is seen: a
        // descriptor closed under an armed read source hands its number to
        // whatever is opened next.
        let readHandle = output.fileHandleForReading
        let fd = readHandle.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
        let source = AgentRunner.makeDrainingLineSource(
            fd: fd, label: "sipai.agy-account.\(UUID().uuidString)", owner: nil,
            onLine: { line in peer.receive(line: line) },
            onEnd: { _ in
                peer.receiveEOF()
                withExtendedLifetime(readHandle) {}
            })
        source.resume()

        let acp = AcpClient(peer: peer)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        var result: T? = nil
        if (try? await acp.initialize(clientVersion: version, forms: false, timeout: ceiling)) != nil {
            result = await body(acp)
        }

        // Its input closed, agy exits on its own; one that has not is stopped.
        peer.finishWriting()
        await Task.detached(priority: .utility) {
            AgentCLIProbe.awaitExit(process)
            AgentCLIProbe.stop(process)
        }.value
        peer.close(reason: "agy account conversation done")
        return result
    }

    /// Whether the Mac has a network path right now, as the system says it:
    /// the first path a monitor is handed, or yes when none comes within a
    /// moment — then agy's own answer stands.
    private static func networkAvailable() async -> Bool {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "sipai.agy-account.path")
        let available = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            // Both closures run on `queue`, which is serial: one resumes.
            let answered = PathAnswer()
            monitor.pathUpdateHandler = { path in
                guard !answered.done else { return }
                answered.done = true
                continuation.resume(returning: path.status == .satisfied)
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) {
                guard !answered.done else { return }
                answered.done = true
                continuation.resume(returning: true)
            }
        }
        monitor.cancel()
        return available
    }

    private final class PathAnswer: @unchecked Sendable {
        var done = false
    }
}
