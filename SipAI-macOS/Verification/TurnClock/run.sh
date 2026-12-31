#!/bin/bash
# Headless check of what the composer's turn clock reads off a session's
# own record: the time it rests on when a session is opened again (after a
# relaunch, or a session SipAI has not driven since it started), and where
# it starts counting for a turn another process is running.
#
# Each of these fails silently — the chip simply disappears, or shows a
# number that is not the turn's:
#
#  * Claude Code: a turn's opening message can sit megabytes behind its
#    end (a long turn's tool output). A reader that gives up past a fixed
#    window answers "no finished turn", and the chip disappears.
#  * Claude Code: a background task's report opens a turn of claude's own,
#    with a user-role record holding claude's `<task-notification>`. The
#    live clock counts from the user's message to the report's end; a
#    reader that takes the notice for the turn's opener times the last
#    report alone — minutes for a turn that ran hours. Kimi Code keeps the
#    same turn in its record as a `turn.prompt` whose origin is the task.
#  * Codex and Kimi Code record each turn's length themselves; a reopened
#    session that never reads it shows no clock at all.
#
# Section 1 drives the REAL claude readers (AgentSession.swift and
# AgentSessionScanner+Turns.swift), sections 2–3 the REAL codex and kimi
# readers, over synthetic transcripts in each tool's own record shapes.
# Section 4 reads the session view for each agent's reopen read.
# Token-free; nothing here runs a CLI.
#
#   ./run.sh                 # this checkout
#   ./run.sh <source-root>   # another checkout, e.g. to watch it fail
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="${1:-$here/../..}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

models="$src/SipAI/Models"
# A checkout from before the walk has no file of its own for it; the
# readers are then all in AgentSession.swift.
turns=()
[ -f "$models/AgentSessionScanner+Turns.swift" ] && turns=("$models/AgentSessionScanner+Turns.swift")

if ! swiftc -O -o "$out/turnclock" \
  "$here/../KimiCode/Stubs.swift" \
  "$models/AttachmentInline.swift" \
  "$models/SkillModel.swift" \
  "$models/SkillModel+Antigravity.swift" \
  "$models/ShellCommands.swift" \
  "$models/AgentSession.swift" \
  ${turns[@]+"${turns[@]}"} \
  "$models/AgentSessionTailer.swift" \
  "$models/AgentHomes.swift" \
  "$models/AntigravitySessions.swift" \
  "$models/AgentEventParsing.swift" \
  "$models/CodexSessions.swift" \
  "$models/CodexSessions+Homes.swift" \
  "$models/CodexRecordedTools.swift" \
  "$models/AgentLaunchOptions.swift" \
  "$models/AgentAccounts.swift" \
  "$models/KimiSessions.swift" \
  "$models/KimiEventParsing.swift" \
  "$here/main.swift" 2>"$out/build.log"; then
  cat "$out/build.log" >&2
  exit 1
fi
"$out/turnclock" "$out/work" "$src/SipAI/Views/Chat/AgentSessionView.swift"
