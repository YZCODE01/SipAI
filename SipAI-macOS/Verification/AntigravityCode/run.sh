#!/bin/bash
# Headless check of how SipAI lists, reopens and deletes the Antigravity
# CLI's conversations (`agy`), and sends them a message, against a store built
# in the shapes agy writes — synthetic records, never a real conversation.
# Token-free: sections 1–7 run no agy, and section 8 runs the installed one
# against a stand-in for its model, in a sandbox.
#
# What regresses silently here, which is why it is pinned:
#
#  * THE LIST IS AGY'S OWN INDEX, READ FROM A COPY. `conversation_summaries
#    .db` is agy's live SQLite database, in WAL mode while agy runs: what was
#    written last is in the write-ahead log, not the database file. The
#    reader copies both into a private folder and opens the copy; a reading
#    that skipped the log would miss the newest conversations, and one that
#    opened the live file would hold locks beside agy. Columns are read by
#    name, so one agy adds changes nothing.
#  * A TRANSCRIPT IS NOT THE CONVERSATION AS SHOWN. agy wraps the user's
#    words in `<USER_REQUEST>` and adds blocks of its own (the local time, a
#    model change), sends Plan mode's message as `/plan <words>`, keeps no
#    tool-call ids (a result is the next `GENERIC` record, in call order),
#    opens each result with `Created At:` lines, and tells the model things
#    itself as `SYSTEM_MESSAGE` records — a background task's report (the
#    agent's work, drawn as a notice) and its notice that background work
#    stopped when it started again (its context, not drawn).
#  * A ROW NEVER LANDS IN THE WRONG PLACE. A conversation's folder is the
#    index's `workspace_uris`, never `$HOME`; one in a temp folder is a
#    probe and is not listed, unless a scheduled task ran it there; a row is
#    dated by the user's last message, never by agy writing afterwards.
#  * DELETE TAKES A CONVERSATION'S FILES, NEVER AGY'S INDEX, AND NOTHING
#    WHILE ANOTHER AGY HAS IT OPEN. agy's own delete removes the files and
#    the conversation's row; SipAI leaves the row — a database agy has open
#    and writes every turn — which agy's lists then leave out. agy's
#    terminal holds `presence/<id>.lock` while it has the conversation open:
#    the lock is TESTED, never taken (nor its file made), and a held one
#    refuses the delete when it is chosen and again when it is confirmed.
#
#  * A TURN RUNS THROUGH `agy acp`, EVERY MODE ALIKE: a headless `agy -p`
#    refuses what Default would ask and ends the turn there. agy keeps none
#    of a turn's mode, model or thinking level for its next process, so a
#    turn states each one its chips name, every time. Its rows are read from
#    agy's own transcript through the reader a reopened conversation uses —
#    the answer lands there a moment after the prompt is answered — and a
#    failed model request is said in the words agy streams for it, since the
#    transcript keeps nothing of it.
#  * A BACKGROUND COMMAND OUTLIVES EVERY WAY AGY EXITS, in a process group of
#    its own, and the turn agy runs on its report is never sent over ACP: the
#    turn is held until agy has answered the report, and Stop ends the
#    command — found while agy lives, ended once agy has gone, so no turn of
#    agy's runs on it. A command the model stops itself (`manage_task`)
#    reports nothing at all: agy's record of the stop is what ends the wait.
#  * NOTHING IN AGY REFUSES A SECOND WRITER: a send is refused while another
#    agy holds the conversation's lock, and a turn run there is followed —
#    started by its records, ended by agy's index, which is the only place
#    agy says a turn is over. The index says a turn runs about a second after
#    it has begun: read sooner, it would end the turn as it starts.
#
# Section 1 is the index, section 2 the scan, section 3 the transcript's
# rows, section 4 the reads beside them (context, dates, the first
# message), section 5 Delete, section 6 the wiring, read off the sources,
# section 7 the runner's rules, asked directly, and 7b the REAL tailer over
# the built store (about 15 s: it waits out the tailer's own sweeps).
# Section 9 is what lists the agent: the chips offer what agy answered it
# offers (its models, each model's levels, its modes — kept between
# launches, since agy writes them to no file), agy is signed in when its
# own `session/list` answers, and the wiring (Listed.swift). Section 8 also
# asks the real agy that question, signed in and signed out, and reads what
# the chips kept from its real answers. And it runs the app's OWN account
# code (AntigravityAccount.swift, compiled whole — Account.swift) against the
# real agy: the question, the sign-in up to the browser and its Cancel, the
# sign-out. The helpers that code stands on are the app's too, extracted
# below: the drain loop every child's output is read through, and the
# bounded wait for a child's exit.
# Section 8 drives the REAL driver (AntigravityAcpTurn) through the REAL peer
# against the REAL `agy acp`, and the REAL tailer against a headless agy,
# token-free: a throwaway
# home whose settings send agy's model requests to gemini_standin.py, inside
# a sandbox that lets agy reach the stand-in and nothing else, keeps it out of
# the account's own home, and runs neither the Keychain's command nor a
# browser. It is skipped where agy is not installed. Re-run it after an
# Antigravity CLI upgrade: every shape it relies on is agy's to change.
#
#   ./run.sh                  # this checkout
#   ./run.sh <source-root>    # another checkout
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="${1:-$here/../..}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

models="$src/SipAI/Models"
if [ ! -f "$models/AntigravitySessions.swift" ]; then
  echo "PRE-FIX: this checkout has no AntigravitySessions.swift — SipAI cannot list or reopen an Antigravity CLI conversation."
  exit 1
fi
if [ ! -f "$models/AntigravityCatalog.swift" ]; then
  echo "PRE-FIX: this checkout has no AntigravityCatalog.swift — SipAI's chips cannot offer the Antigravity CLI's models, levels or modes."
  exit 1
fi
if [ ! -f "$models/AntigravityAcpTurn.swift" ]; then
  echo "PRE-FIX: this checkout has no AntigravityAcpTurn.swift — SipAI cannot send a message to the Antigravity CLI."
  exit 1
fi

# The app's own helpers under the account's code, never a copy of them.
runner="$models/AgentRunner.swift"
updates="$models/AgentCLIUpdates.swift"
{
  echo "import Foundation"
  echo "import Darwin"
  echo "enum AgentRunner {"
  echo "    /// The environment the account's child gets: set by the harness."
  echo "    static var harnessEnvironment: [String: String] = [:]"
  echo "    static func buildEnvironment() -> [String: String] { harnessEnvironment }"
  awk '/static func makeDrainingLineSource\(/ {inside=1}
       inside {print}
       inside && /^    }$/ {exit}' "$runner"
  awk '/private final class DrainState/ {inside=1}
       inside {print}
       inside && /^    }$/ {exit}' "$runner"
  echo "}"
  echo "enum AgentCLIProbe {"
  grep -m1 'static let terminateGrace: TimeInterval' "$updates"
  awk '/nonisolated static func stop\(_ p: Process\)/ {inside=1}
       inside {print}
       inside && /^    }$/ {exit}' "$updates"
  awk '/nonisolated static func awaitExit\(_ p: Process\)/ {inside=1}
       inside {print}
       inside && /^    }$/ {exit}' "$updates"
  echo "}"
} > "$out/AccountExtracted.swift"
for required in "static func makeDrainingLineSource(" "final class DrainState" \
                "static let terminateGrace" "static func stop(_ p: Process)" \
                "static func awaitExit(_ p: Process)"; do
  if ! grep -qF "$required" "$out/AccountExtracted.swift"; then
    echo "FAIL: could not extract \"$required\" — the helper moved or was renamed" >&2
    exit 1
  fi
done

if ! swiftc -O -o "$out/harness" \
  "$here/../KimiCode/Stubs.swift" \
  "$models/AttachmentInline.swift" \
  "$models/SkillModel.swift" \
  "$models/SkillModel+Antigravity.swift" \
  "$models/ShellCommands.swift" \
  "$models/AgentSession.swift" \
  "$models/AgentSessionScanner+Turns.swift" \
  "$models/AgentSessionTailer.swift" \
  "$models/AgentHomes.swift" \
  "$models/AgentEventParsing.swift" \
  "$models/CodexSessions.swift" \
  "$models/CodexSessions+Homes.swift" \
  "$models/CodexRecordedTools.swift" \
  "$models/AgentLaunchOptions.swift" \
  "$models/AgentAccounts.swift" \
  "$models/KimiSessions.swift" \
  "$models/KimiEventParsing.swift" \
  "$models/AntigravitySessions.swift" \
  "$models/AgentQuestions.swift" \
  "$models/ApprovalCardRules.swift" \
  "$models/JSONRPCLinePeer.swift" \
  "$models/AgentRPCTurn.swift" \
  "$models/Acp.swift" \
  "$models/AntigravityAcp.swift" \
  "$models/AntigravityAcpTurn.swift" \
  "$models/AntigravityCatalog.swift" \
  "$models/AntigravityChatOnly.swift" \
  "$models/AgentTurnFrontEnd.swift" \
  "$models/AntigravityAccount.swift" \
  "$models/AntigravitySessionFork.swift" \
  "$models/AgentSessionFork.swift" \
  "$models/ChildProcessGroups.swift" \
  "$out/AccountExtracted.swift" \
  "$here/Account.swift" \
  "$here/Listed.swift" \
  "$here/main.swift" 2>"$out/build.log"; then
  cat "$out/build.log" >&2
  exit 1
fi

# agy keeps its files under HOME, and so does the reader: the store is
# built under a throwaway one.
mkdir -p "$out/home"
HOME="$out/home" perl -e 'alarm 600; exec @ARGV' "$out/harness" "$src"
