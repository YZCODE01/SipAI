// RaisedHand.swift
// The raised hand. A card of a session's — a question, a tool call or a
// plan to approve — waits on the user, so the session's row shows a hand
// where its pulse was, with no second sign after the name, and every row
// that stands for that session says the same.
//
//  1d. The rules, run: AgentSessionsSection+LiveState.swift compiled whole
//      against stand-ins for the three managers it reads (Stubs.swift).
//      The one that goes wrong quietly is a scheduled task's: the
//      scheduler calls a run "running" for its whole length, waiting
//      included, so a task whose only run waits would pulse beside the
//      hand.
//  2e. The wiring, read from the sources: the hand in the glyph's slot and
//      nothing after the name; the folded group, the collapsed section and
//      the task row all handed the same card; the pulse on each of them
//      asked of `isPulsing`; the words in the catalog.
//  3d. The row's glyph, drawn at 1x and 2x, light and dark: the hand whole
//      inside the 14 pt slot, solid, in the pulse's orange, over a pulse
//      and a steady dot alike; and still, where a pulse beats.
//  3e. The hand on the real folded header and the real section header, at
//      every width, name and size the dots are drawn at: right after the
//      text, the pulse and the steady dot 8 pt apart behind it, the count
//      or menu unmoved, and the header no taller for it.

import SwiftUI
import AppKit

// MARK: - 1d. The rules

/// The section's tests, over managers that say exactly this.
private func section(running: Set<String> = [], elsewhere: Set<String> = [],
                     cards: [StandInCard] = [], firing: Set<String> = [],
                     unread: Set<String> = []) -> AgentSessionsSection {
    let section = AgentSessionsSection()
    for id in running { section.agents.inFlightSends[id] = "token" }
    section.agents.externalInFlightSessions = elsewhere
    section.agents.unread = unread
    section.mcpBridge.pending = cards
    section.scheduler.firing = firing
    return section
}

private func row(_ id: String) -> AgentListItem { .regular(AgentSession(id: id)) }

private func task(_ runs: String...) -> AgentListItem {
    .scheduled(ScheduledAgentTask(name: "nightly", sessions: runs.map { AgentSession(id: $0) }))
}

/// What a row — or a header over these rows, put together the way
/// `listLayout` does — draws, in words.
private func says(_ section: AgentSessionsSection, _ items: AgentListItem...) -> String {
    var parts: [String] = []
    switch items.compactMap(section.waitingCard(in:)).min() {
    case .question?: parts.append("hand for a question")
    case .approval?: parts.append("hand for an approval")
    case nil: break
    }
    if items.contains(where: section.isPulsing) { parts.append("pulse") }
    if items.contains(where: section.isUnread) { parts.append("steady dot") }
    return parts.isEmpty ? "nothing" : parts.joined(separator: " + ")
}

func checkRaisedHandRules() {
    print("1d. what a row says while a card waits on the user")
    func expect(_ label: String, _ got: String, _ wanted: String) {
        check(label, got == wanted, "— it says \(got), not \(wanted)")
    }
    let question = StandInCard(sessionId: "s", isQuestion: true)
    let approval = StandInCard(sessionId: "s", isQuestion: false)

    expect("a running session with nothing to ask pulses",
           says(section(running: ["s"]), row("s")), "pulse")
    let asking = section(running: ["s"], cards: [question])
    expect("its question takes the pulse's place", says(asking, row("s")), "hand for a question")
    asking.mcpBridge.pending = []
    expect("…and answered, the pulse is back", says(asking, row("s")), "pulse")
    expect("a tool call or a plan to approve does the same",
           says(section(running: ["s"], cards: [approval]), row("s")), "hand for an approval")
    expect("with both waiting, the question is what is named",
           says(section(running: ["s"], cards: [approval, question]), row("s")), "hand for a question")
    expect("another session's card raises no hand here",
           says(section(running: ["s"], cards: [StandInCard(sessionId: "t", isQuestion: true)]), row("s")), "pulse")
    expect("…nor does a card whose session is not known yet",
           says(section(running: ["s"], cards: [StandInCard(sessionId: nil, isQuestion: true)]), row("s")), "pulse")
    expect("a turn another process runs waits the same way",
           says(section(elsewhere: ["s"], cards: [approval]), row("s")), "hand for an approval")

    // A card can wait on a session SipAI is not following: a turn left
    // running by an earlier launch, its session not opened since.
    let orphan = section(cards: [approval], unread: ["other"])
    expect("a card of a session no run is on record for still raises its hand",
           says(orphan, row("s")), "hand for an approval")
    check("…and stands with the running rows, so \"Show all\" can never hide it",
          orphan.tier(row("s")) == .running, "— placed at \(orphan.tier(row("s")))")
    check("a waiting row is placed where it was while it pulsed",
          section(running: ["s"], cards: [question]).tier(row("s")) == .running
            && section(running: ["s"]).tier(row("s")) == .running)
    check("State files a waiting row, and a task with one, under Waiting for you",
          asking.groupState(for: row("s")) == .working
            && section(running: ["s"], cards: [question]).groupState(for: row("s")) == .awaitingApproval
            && section(running: ["s"], cards: [question]).groupState(for: task("s")) == .awaitingApproval)

    // The scheduler calls a run "running" from its start to its end.
    expect("a task whose only run waits shows the hand and does NOT pulse, though its run is still going",
           says(section(running: ["s"], cards: [question], firing: ["nightly"]), task("s")), "hand for a question")
    expect("…with another run working, both",
           says(section(running: ["s", "t"], cards: [question], firing: ["nightly"]), task("s", "t")),
           "hand for a question + pulse")
    expect("…with a finished run nobody has opened, the hand and the steady dot",
           says(section(running: ["s"], cards: [question], firing: ["nightly"], unread: ["u"]), task("s", "u")),
           "hand for a question + steady dot")
    expect("a task being fired, its run with no session yet, pulses",
           says(section(firing: ["nightly"]), task()), "pulse")
    expect("…older, finished runs beside it change nothing",
           says(section(firing: ["nightly"]), task("old")), "pulse")
    expect("a task with nothing going says nothing", says(section(), task("old")), "nothing")

    let mixed = section(running: ["s", "t"], cards: [question], unread: ["u"])
    expect("a header over a waiting, a working and an unopened row says all three",
           says(mixed, row("s"), row("t"), row("u")), "hand for a question + pulse + steady dot")
    expect("…and over the waiting one alone, the hand alone: its rows are what it says",
           says(mixed, row("s"), row("v")), "hand for a question")
    expect("a question anywhere in the group is what the header names, over an approval",
           says(section(running: ["s", "t"], cards: [StandInCard(sessionId: "t", isQuestion: false), question]),
                row("t"), row("s")), "hand for a question")
}

// MARK: - 2e. The wiring

func checkRaisedHandWiring() {
    print("2e. the raised hand's wiring")
    let hand = slice(signals, from: "struct WaitingHand: View {", to: "\n}\n")
    let rowGlyph = slice(signals, from: "struct SessionRowGlyph: View {", to: "\n}\n")
    let sessionRow = body(of: "sessionRow(", in: sec)
    let taskRow = body(of: "scheduledTaskRow(", in: sec)
    /// What is drawn between two marks of a row, comments already gone.
    func drawn(_ text: Substring, after a: String, before b: String) -> String {
        between(text, a, b).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    check("the hand is the notice's own: the filled hand, in the pulse's orange",
          hand.contains("Image(systemName: \"hand.raised.fill\")")
            && hand.contains(".foregroundStyle(Color.orange)")
            && code("SipAI-macOS/SipAI/Views/Sidebar/SidebarBrandLockup.swift")
                .contains("case .needsAction: return \"hand.raised.fill\""),
          "— one sign for \"needs you\", beside the logo and in the list")
    check("…and holds still: no clock, no animation",
          !hand.isEmpty && !hand.contains("TimelineView") && !hand.contains("nimation") && !hand.contains("@State"))
    check("a session's row hands its glyph the card that waits",
          sessionRow.contains("SessionRowGlyph(icon: sessionIcon(for: session),")
            && sessionRow.contains("waiting: waitingCard(session.id),")
            && !sec.contains("func leadingGlyph("))
    check("…the hand before the pulse, the pulse before the steady dot, the icon last",
          precedes("if let waiting {", "WaitingHand(card: waiting)", in: rowGlyph)
            && precedes("WaitingHand(card: waiting)", "} else if running {", in: rowGlyph)
            && precedes("} else if running {", "ActivityDot()", in: rowGlyph)
            && precedes("ActivityDot()", "} else if unread {", in: rowGlyph)
            && precedes("} else if unread {", "UnreadDot()", in: rowGlyph)
            && precedes("UnreadDot()", "Image(systemName: icon)", in: rowGlyph))
    check("nothing is drawn after a session's name but its time — the yellow sign is gone",
          drawn(sessionRow, after: ".truncationMode(.tail)", before: "Spacer(minLength: 4)").isEmpty
            && !sec.contains("ApprovalBadge") && !sec.contains("exclamationmark.circle"),
          "— the row says it once, in the glyph's place")
    check("…nor after a task's name and its status tag",
          drawn(taskRow, after: "Text(verbatim: status)", before: "Spacer(minLength: 4)").hasSuffix(".fixedSize()\n                        }"),
          "— \(drawn(taskRow, after: "Text(verbatim: status)", before: "Spacer(minLength: 4)").suffix(60))")

    let layout = body(of: "listLayout(", in: sec)
    check("a folded group's card is the most pressing of ALL its rows, taken before any trim",
          precedes("let waiting = group.items.compactMap(waitingCard(in:)).min()", "if perGroup {", in: layout)
            && occurrences("waiting: waiting,", in: String(layout)) == 4
            && sec.contains("waiting: entry.waiting,"),
          "— a header must say what its rows say, the ones behind \"Show all\" included")
    let sectionWaiting = slice(sec, from: "private var sectionWaiting: WaitingCard? {", to: "\n    }\n")
    check("a collapsed section's is the most pressing of its sessions and its tasks' runs",
          sec.contains("waiting: sectionWaiting,") && sectionWaiting.contains("sectionRegularSessions")
            && sectionWaiting.contains("sectionScheduledTasks") && sectionWaiting.contains(".min()"))
    let spoken = slice(signals, from: "static func accessibilityText(waiting: WaitingCard?,", to: "\n    }\n")
    check("VoiceOver hears the hand first, on a folded group and on a task's row",
          precedes("if let waiting { parts.append(waiting.accessibilityText) }",
                   "if live { parts.append(ActivityDot.accessibilityText) }", in: spoken)
            && body(of: "groupHeaderRow(", in: sec).contains("GroupActivityDots.accessibilityText(waiting: waiting,")
            && taskRow.contains("let spoken = GroupActivityDots.accessibilityText(waiting: waiting,")
            && taskRow.contains(".accessibilityValue([scheduleStatusLabel(task), spoken]"))
    check("…in two sentences, one for a question and one for an approval, both translated",
          WaitingCard.question.accessibilityText == "Session is waiting for your answer"
            && WaitingCard.approval.accessibilityText == "Session is waiting for approval"
            && zhHans(WaitingCard.question.accessibilityText) != nil
            && zhHans(WaitingCard.approval.accessibilityText) != nil)
}

// MARK: - Pixels

/// One view drawn at a scale and in a look, on that look's plain ground.
private struct Drawn {
    let w: Int, h: Int
    let px: [UInt8]
    static let light = Color.white
    static let dark = Color(.sRGB, red: 44 / 255, green: 44 / 255, blue: 46 / 255)

    @MainActor
    init?<V: View>(_ view: V, scale: CGFloat, dark: Bool = false) {
        let renderer = ImageRenderer(content: view
            .background(dark ? Self.dark : Self.light)
            .environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        self.init(image)
    }

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let done: Bool = px.withUnsafeMutableBytes { raw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard done else { return nil }
        (self.w, self.h, self.px) = (w, h, px)
    }

    func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * w + x) * 4
        return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
    }
    /// How far apart two colours are, in the channel they differ most in.
    static func apart(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2))
    }
    /// The box of everything drawn: every pixel that is not the ground,
    /// which the top-left corner shows.
    var ink: (x: ClosedRange<Int>, y: ClosedRange<Int>, count: Int)? {
        let ground = rgb(0, 0)
        var xs = Set<Int>(), ys = Set<Int>(), count = 0
        for y in 0..<h { for x in 0..<w where Self.apart(rgb(x, y), ground) > 24 {
            xs.insert(x); ys.insert(y); count += 1
        } }
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return nil }
        return (x0...x1, y0...y1, count)
    }
    /// How many pixels are `colour` itself, not an edge blended with the ground.
    func solid(_ colour: (Int, Int, Int)) -> Int {
        var count = 0
        for y in 0..<h { for x in 0..<w where Self.apart(rgb(x, y), colour) <= 3 { count += 1 } }
        return count
    }
}

/// The runs of neighbouring columns in a sorted set: one per thing drawn,
/// where `gap` is the most a single thing leaves empty inside itself.
private func pieces(_ columns: [Int], gap: Int) -> [ClosedRange<Int>] {
    var out: [ClosedRange<Int>] = []
    for x in columns {
        if let last = out.last, x - last.upperBound <= gap + 1 {
            out[out.count - 1] = last.lowerBound...x
        } else {
            out.append(x...x)
        }
    }
    return out
}

// MARK: - 3d. The row's glyph

@MainActor
func checkRaisedHandGlyph() {
    print("3d. the session row's glyph, rendered (real view, offscreen)")
    func glyph(_ waiting: WaitingCard? = nil, running: Bool = false, unread: Bool = false) -> SessionRowGlyph {
        SessionRowGlyph(icon: "bubble.left.and.text.bubble.right", waiting: waiting,
                        running: running, unread: unread)
    }
    let pad: CGFloat = 4
    var faults: [String: [String]] = [:]
    func fault(_ rule: String, _ detail: String) { faults[rule, default: []].append(detail) }
    let slotRule = "the hand is drawn whole inside the row's 14 pt slot, a hand's size and not a dot's"
    let solidRule = "…solid, in the pulse's own orange — most of what is drawn is that orange, not an outline"
    let wins = "…the same hand whether or not the session runs or has an unopened run"
    let others = "without a card: the pulse, else the blue steady dot, else the grey icon, all in the slot"
    for (s, dark) in [(1, false), (1, true), (2, false), (2, true)] {
        let scale = CGFloat(s), at = "@\(s)x \(dark ? "dark" : "light")"
        guard let hand = Drawn(glyph(.question, running: true, unread: true).padding(pad), scale: scale, dark: dark),
              let ink = hand.ink,
              let orange = Drawn(Color.orange.frame(width: 4, height: 4), scale: scale, dark: dark)?.rgb(1, 1),
              let blue = Drawn(SipDesign.blue.frame(width: 4, height: 4), scale: scale, dark: dark)?.rgb(1, 1),
              let outline = Drawn(Image(systemName: "hand.raised").font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.orange).frame(width: 14, height: 14).padding(pad),
                                  scale: scale, dark: dark), let outlineInk = outline.ink
        else { fault(slotRule, "\(at): no render"); continue }

        // The slot is 4…18 pt of the 22 pt picture.
        let slot = (4 * s)...(18 * s - 1)
        let wide = Double(ink.x.count) / Double(s), tall = Double(ink.y.count) / Double(s)
        if !slot.contains(ink.x.lowerBound) || !slot.contains(ink.x.upperBound)
            || !slot.contains(ink.y.lowerBound) || !slot.contains(ink.y.upperBound)
            || !(8.5...11.5).contains(wide) || !(11.5...14).contains(tall) {
            fault(slotRule, "\(at): drawn at x \(ink.x), y \(ink.y) — \(wide) × \(tall) pt")
        }
        // The share of what is drawn that is the orange itself; the outline
        // hand is the control, or a check on "solid" proves nothing.
        let share = Double(hand.solid(orange)) / Double(ink.count)
        let outlineShare = Double(outline.solid(orange)) / Double(outlineInk.count)
        if share < 0.5 || share < outlineShare + 0.2 {
            fault(solidRule, "\(at): \(Int(share * 100)) % solid, the outline \(Int(outlineShare * 100)) %")
        }
        for (running, unread) in [(false, false), (true, false), (false, true)] {
            if Drawn(glyph(.approval, running: running, unread: unread).padding(pad),
                     scale: scale, dark: dark)?.px != hand.px {
                fault(wins, "\(at): running \(running), unread \(unread)")
            }
        }
        let pulse = Drawn(glyph(running: true, unread: true).padding(pad), scale: scale, dark: dark)
        let steady = Drawn(glyph(unread: true).padding(pad), scale: scale, dark: dark)
        let icon = Drawn(glyph().padding(pad), scale: scale, dark: dark)
        // The pulse is caught at any point of its beat, so it is held to its
        // size and to being warm, not to a shade.
        if let box = pulse?.ink, let mid = pulse?.rgb(11 * s, 11 * s),
           box.x.count <= 7 * s, box.y.count <= 7 * s, mid.0 > mid.2 + 20 {} else {
            fault(others, "\(at): the pulse \(String(describing: pulse?.ink))")
        }
        if let box = steady?.ink, let middle = steady?.rgb(11 * s, 11 * s),
           box.x.count <= 7 * s, Drawn.apart(middle, blue) <= 3 {} else {
            fault(others, "\(at): the steady dot \(String(describing: steady?.ink))")
        }
        if let box = icon?.ink, let icon, box.x.count > 10 * s,
           (0..<icon.w * icon.h).allSatisfy({ i in
               let p = icon.rgb(i % icon.w, i / icon.w)
               return max(p.0, p.1, p.2) - min(p.0, p.1, p.2) <= 24
           }) {} else {
            fault(others, "\(at): the icon \(String(describing: icon?.ink))")
        }
    }
    for rule in [slotRule, solidRule, wins, others] {
        check(rule, faults[rule] == nil, "— \((faults[rule] ?? []).prefix(3).joined(separator: "; "))")
    }
    let sizes = [glyph(.question), glyph(running: true), glyph(unread: true), glyph()]
        .map { NSHostingView(rootView: $0).fittingSize }
    check("every state is laid out 14 × 14, so the name never moves as one takes another's place",
          sizes.allSatisfy { $0 == CGSize(width: 14, height: 14) }, "— \(sizes)")

    // Over a beat and a half, at the display's own scale: the hand never
    // changes, where the pulse — the control — does.
    func frames(_ view: SessionRowGlyph) -> Set<[UInt8]> {
        let host = NSHostingView(rootView: view.padding(pad).background(Color.white)
            .environment(\.colorScheme, .light))
        host.frame = NSRect(x: 0, y: 0, width: 22, height: 22)
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 22, height: 22),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        var seen = Set<[UInt8]>()
        for _ in 0..<16 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            if let image = rep.cgImage, let drawn = Drawn(image) { seen.insert(drawn.px) }
        }
        window.orderOut(nil)
        return seen
    }
    let still = frames(glyph(.question, running: true)).count, beating = frames(glyph(running: true)).count
    check("the hand holds still through a beat and a half, where the pulse beats",
          still == 1 && beating > 4, "— \(still) picture(s) of the hand, \(beating) of the pulse")
}

// MARK: - 3e. The headers

/// One header shape at one width and size, drawn for what is asked of it.
private struct HeaderShape: CustomStringConvertible {
    let kind: String, name: String, short: Bool
    let width: CGFloat, tier: FontTier
    let draw: (_ open: Bool, _ waiting: WaitingCard?, _ live: Bool, _ unread: Bool) -> AnyView
    var description: String { "\(name), \(Int(width)) pt, \(tier.rawValue)" }
}

@MainActor
private func headerShapes() -> [HeaderShape] {
    var out: [HeaderShape] = []
    for tier in FontTier.allCases {
        for (name, label, detail) in agentNames {
            for width: CGFloat in [142, 200, 392] {
                out.append(HeaderShape(kind: "agent group", name: name, short: label == "Work", width: width,
                                       tier: tier) { open, waiting, live, unread in
                    AnyView(AgentGroupHeaderLabel(label: label, detail: detail, count: 128, folded: !open,
                                                  waiting: waiting, live: live, unread: unread,
                                                  titleSize: SipFont.sidebarRow(tier.scale)))
                })
            }
        }
        for (name, title) in sectionNames {
            for width: CGFloat in [174, 260, 424] {
                out.append(HeaderShape(kind: "section", name: name, short: title == "Codex", width: width,
                                       tier: tier) { open, waiting, live, unread in
                    sectionHeader(title, expanded: open, waiting: waiting, live: live, unread: unread, tier: tier)
                })
            }
        }
    }
    return out
}

@MainActor
func checkRaisedHandHeaders() {
    print("3e. the hand on a folded group and a collapsed section, rendered (real views, offscreen)")
    let shapes = headerShapes()
    for kind in ["agent group", "section"] {
        let mine = shapes.filter { $0.kind == kind }
        var missing: [String] = [], stray: [String] = [], detached: [String] = [], behind: [String] = []
        var trailing: [String] = [], taller: [String] = [], spacing: [String] = [], moved: [String] = []
        for shape in mine {
            guard let idle = columns(shape.draw(false, nil, false, false), width: shape.width),
                  let hand = columns(shape.draw(false, .question, false, false), width: shape.width),
                  let all = columns(shape.draw(false, .approval, true, true), width: shape.width),
                  let open = columns(shape.draw(true, .question, true, true), width: shape.width)
            else { missing.append("\(shape): no render"); continue }
            if !open.orange.isEmpty || !open.blue.isEmpty { stray.append("\(shape)") }

            // One orange piece, a hand wide; nothing blue.
            let alone = pieces(hand.orange, gap: Int(2 * scale))
            guard alone.count == 1, let drawn = alone.first, hand.blue.isEmpty,
                  (9 * scale...11 * scale).contains(CGFloat(drawn.count)) else {
                missing.append("\(shape): orange \(alone), blue \(hand.blue.count) col"); continue
            }
            // Right after the text — the stack's 4 pt, the glyph's own side
            // and a letter's — with nothing of the text behind it.
            if let textEnd = hand.ink.last(where: { $0 < drawn.lowerBound }),
               drawn.lowerBound - textEnd > Int((4 + 4) * scale) {
                detached.append("\(shape): \(drawn.lowerBound - textEnd) px after the text")
            }
            let edge = hand.trailing?.lowerBound ?? Int.max
            if let after = hand.ink.first(where: { $0 > drawn.upperBound && $0 < edge }) {
                behind.append("\(shape): ink at \(after), hand \(drawn)")
            }
            // The count, or the menu, is where it was and clear of the last
            // of the three; the header is as tall as it was.
            let last = all.blue.last ?? Int.max
            if hand.trailing != idle.trailing || all.trailing != idle.trailing
                || last + Int(2 * scale) > (idle.trailing?.lowerBound ?? 0) {
                trailing.append("\(shape): \(String(describing: all.trailing)), alone \(String(describing: idle.trailing)), dots end \(last)")
            }
            if hand.height != idle.height || all.height != idle.height {
                taller.append("\(shape): \(hand.height) px with the hand, \(idle.height) without")
            }
            // Hand, pulse, steady dot, 8 pt apart, edge to edge.
            let both = pieces(all.orange, gap: Int(2 * scale))
            guard both.count == 2, let blue = all.blue.first else {
                spacing.append("\(shape): orange \(both), blue \(all.blue.count) col"); continue
            }
            let step = Int(8 * scale) + 1
            if abs(both[1].lowerBound - both[0].upperBound - step) > 1 || abs(blue - both[1].upperBound - step) > 1 {
                spacing.append("\(shape): hand \(both[0]), pulse \(both[1]), steady dot at \(blue)")
            }
            if shape.short && both[0] != drawn {
                moved.append("\(shape): \(both[0]) with the dots, \(drawn) alone")
            }
        }
        func report(_ label: String, _ bad: [String]) {
            check("\(kind): \(label)", bad.isEmpty,
                  "— \(bad.count) of \(mine.count): \(bad.prefix(3).joined(separator: "; "))")
        }
        report("folded over a waiting row, the hand shows — at every width, name and size", missing)
        report("…and not when open: the row's own hand says it", stray)
        report("…right after the text, after the \"…\" when the name is cut", detached)
        report("…with nothing of the text drawn behind it", behind)
        report("…the \(kind == "section" ? "menu" : "count") where it was, and clear of it", trailing)
        report("…and the header no taller, so no row below it moves as a question arrives", taller)
        report("with all three, the hand, the pulse and the steady dot stand 8 pt apart, in that order", spacing)
        report("…the hand exactly where it is alone", moved)
    }
}
