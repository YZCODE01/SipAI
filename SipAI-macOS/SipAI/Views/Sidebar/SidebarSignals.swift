// SidebarSignals.swift
// What a sidebar row says about the session or chat it stands for, in one
// place because every list in that column says it the same way: the
// raised hand while a card waits on the user, the pulsing dot while a run
// is going, the steady dot while a finished run is unopened — one of them
// in a session row's glyph (`SessionRowGlyph`), as many as are true on a
// row that stands for several others (`GroupActivityDots`).

import SwiftUI

// MARK: - The raised hand

/// The card a session's turn has put up for the user. In the order a row
/// standing for several sessions names them: a question before an
/// approval (`min()`).
enum WaitingCard: Int, Comparable {
    /// A question of the agent's, to answer.
    case question
    /// A tool call, a plan or a link, to allow or not.
    case approval

    static func < (lhs: WaitingCard, rhs: WaitingCard) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// What the hand says to VoiceOver. Also part of the spoken VALUE of a
    /// folded group's header and a task's row, whose own labels replace
    /// the hand's — one sentence for all, like the dots'.
    var accessibilityText: String {
        switch self {
        case .question:
            return String(localized: "Session is waiting for your answer",
                          comment: "Accessibility label for the sidebar's raised hand: the agent asked a question")
        case .approval:
            return String(localized: "Session is waiting for approval",
                          comment: "Accessibility label for the sidebar's raised hand: a tool call or a plan to approve")
        }
    }
}

/// A raised hand: the session needs the user. It takes the pulse's place,
/// even where the turn works on behind its card (Codex can ask without
/// stopping): what the user has to do outranks what the agent is doing.
/// The notices beside the sidebar's logo raise the same hand
/// (`SidebarNoticeBubble`). In the pulse's orange — the run is not over —
/// and still, since a beat says "working" and this says "your turn".
///
/// Laid out in a box as short as a dot: the glyph is taller than a small
/// header's line of text, and at its own height it would push that header,
/// and every row under it, down each time a question arrives. The box is
/// about as wide as the hand is drawn, so on a header the pulse follows it
/// at the gap the two dots keep.
struct WaitingHand: View {
    let card: WaitingCard

    var body: some View {
        Image(systemName: "hand.raised.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.orange)
            .frame(width: 11, height: 6)
            .accessibilityLabel(card.accessibilityText)
    }
}

// MARK: - Live-row activity dot

/// A small pulsing orange dot indicating a row's conversation is
/// currently working — an agent runner streaming a turn, or a chat
/// waiting on a reply.
///
/// Shared by both sidebar lists on purpose: the two sit in one column,
/// so "this one is live" has to look the same in each. It lives here
/// rather than in either section for the same reason `relativeFormatter`
/// is duplicated with a comment pointing at its twin — one sidebar, one
/// vocabulary.
///
/// The beat is the fill's alpha, read off the clock — never a view
/// opacity animated from `onAppear`. So the pulse is drawn exactly the
/// way `UnreadDot` is, the same 6 pt circle with a different fill, and
/// the two cannot land at different heights when they sit side by side
/// (`GroupActivityDots`). A repeating animation started as a view
/// appears also carries whatever else changes in that update with it —
/// the way a pulse can drift where a steady dot does not — and a clock
/// has no transaction to carry anything. Every pulse in the sidebar
/// reads the same clock, so they beat together.
struct ActivityDot: View {
    /// What the dot says to VoiceOver. Also the spoken VALUE of a folded
    /// session-group header drawing one, whose own label replaces the
    /// dot's — one sentence for both, so they cannot drift apart.
    static var accessibilityText: String {
        String(localized: "Session is running",
               comment: "Accessibility label for the sidebar activity dot")
    }

    /// Half a beat: full to faint, or faint back to full.
    static let halfBeat: TimeInterval = 0.8
    /// The alpha at the faint end of the beat.
    static let faintest: Double = 0.4

    /// The dot's alpha at `date`: 1 at the top of every beat, `faintest`
    /// at its foot, eased in and out between.
    static func alpha(at date: Date) -> Double {
        let halves = date.timeIntervalSinceReferenceDate / halfBeat
        let phase = halves - 2 * (halves / 2).rounded(.down)   // 0 ..< 2
        let x = phase <= 1 ? phase : 2 - phase                  // 0 → 1 → 0
        let eased = x * x * (3 - 2 * x)
        return 1 - (1 - faintest) * eased
    }

    var body: some View {
        // Thirty steps a second is smooth for a 6 pt dot fading over
        // 0.8 s, and costs a third of a display-rate animation.
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            Circle()
                .fill(Color.orange.opacity(Self.alpha(at: context.date)))
                .frame(width: 6, height: 6)
        }
        .accessibilityLabel(Self.accessibilityText)
    }
}

/// The steady form of `ActivityDot`: the run FINISHED and the session —
/// or the chat — has not been opened since. The pulse's size, holding
/// still — in the pulse's place on a session or chat row, beside it on a
/// row that stands for several (`GroupActivityDots`) — so the row still
/// says "look here" without claiming anything is running. It goes when
/// the user opens the row (`AgentManager.noteOpenSession`,
/// `ChatManager.noteOpenChat`), never on a timer.
///
/// Blue — the mode chip's `SipDesign.blue`, the badge's colour for news —
/// never the pulse's orange. The pulse runs between full and 40 %
/// opacity, so at the top of every beat an orange pulse IS a steady
/// orange dot, and the two could only be told apart by watching one for
/// a second.
///
/// The same circle as `ActivityDot`, drawn the same way — a 6 pt frame
/// and a fill — so a pair of them lines up by construction. A view of its
/// own all the same: the two say different things to VoiceOver.
struct UnreadDot: View {
    /// Also the spoken VALUE of a folded header drawing one — one
    /// sentence for both, like `ActivityDot.accessibilityText`.
    static var accessibilityText: String {
        String(localized: "Finished, not opened yet",
               comment: "Accessibility label for the sidebar's steady dot — a run finished and the session (or chat) has not been opened since")
    }

    var body: some View {
        Circle()
            .fill(SipDesign.blue)
            .frame(width: 6, height: 6)
            .accessibilityLabel(Self.accessibilityText)
    }
}

/// What a row standing for OTHER rows says about them: the raised hand
/// while one of them waits on the user, the pulse while one of them is
/// running with nothing to ask, the steady dot while one of them finished
/// and has not been opened — and every one of these that is true, in that
/// order. A group routinely holds a running session beside a finished one
/// nobody has opened, and a pulse drawn alone would hide the second until
/// the first had finished too.
///
/// One view for every such row — a folded agent or chat group's title
/// line, a collapsed section's header, a scheduled task's row (for its
/// runs) — so they keep one order and one gap wherever they are drawn.
/// The caller decides WHETHER to draw it (a header only while folded or
/// collapsed, and every caller only when one of them is true, so a row
/// with nothing to say spends no spacing on an empty view); this decides
/// what.
///
/// The gap is 8 pt — more than a dot's own width, so they read as
/// separate signals rather than one smudge.
struct GroupActivityDots: View {
    /// The space between one signal and the next.
    static let spacing: CGFloat = 8

    /// Nil for a chat group, always: a chat puts up no card.
    let waiting: WaitingCard?
    let live: Bool
    let unread: Bool

    var body: some View {
        HStack(spacing: Self.spacing) {
            if let waiting {
                WaitingHand(card: waiting)
            }
            if live {
                ActivityDot()
            }
            if unread {
                UnreadDot()
            }
        }
        .fixedSize()
    }

    /// The same statement for a header whose own accessibility label
    /// replaces theirs: each one's own sentence, in the order they are
    /// drawn, in the shape VoiceOver already reads a header that keeps its
    /// children's.
    static func accessibilityText(waiting: WaitingCard?, live: Bool, unread: Bool) -> String {
        var parts: [String] = []
        if let waiting { parts.append(waiting.accessibilityText) }
        if live { parts.append(ActivityDot.accessibilityText) }
        if unread { parts.append(UnreadDot.accessibilityText) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - A session row's glyph

/// An agent session row's leading glyph. What the session has to say takes
/// the place of its icon, the most pressing first: the raised hand while a
/// card waits on the user, the pulse while a run goes on, the steady dot
/// while its finished run is unopened. With nothing to say, the icon of
/// where the session came from.
///
/// All of them share one fixed frame so the title never shifts when they
/// swap. The frame is fixed in BOTH axes and the swap is explicitly
/// unanimated. The glyphs have very different intrinsic sizes — the
/// activity dot is 6 pt, `bubble.left.and.text.bubble.right` is wider than
/// the frame itself — and a width-only frame centres them, which lands the
/// drawn glyph on a fractional pixel that can round differently from one
/// render pass to the next. Opening a session publishes a new runner, so
/// clicking quickly between sessions re-renders every row in rapid
/// succession, and that rounding would read as the icon jittering sideways
/// while the title (pinned to the frame, not the glyph) stays put.
///
/// A type of its own, taking plain values, so it can be rendered headless
/// (`Verification/SidebarGroupActivity`).
struct SessionRowGlyph: View {
    /// The row's icon by origin.
    let icon: String
    let waiting: WaitingCard?
    let running: Bool
    let unread: Bool

    var body: some View {
        Group {
            if let waiting {
                WaitingHand(card: waiting)
            } else if running {
                ActivityDot()
            } else if unread {
                UnreadDot()
            } else {
                Image(systemName: icon)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 14, height: 14)
        // No enclosing transaction may animate one glyph into the
        // other: this is a state swap, not a movement.
        .animation(nil, value: waiting)
        .animation(nil, value: running)
        .animation(nil, value: unread)
    }
}
