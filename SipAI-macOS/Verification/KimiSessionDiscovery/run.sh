#!/bin/bash
# Which session did a new kimi turn create? Pins the rule SipAI uses to
# read a draft's session id back off kimi's store — the session holding
# the words the turn sent, and only when exactly one does — and REPRODUCES
# the race it closes: two real `kimi --prompt` runs started together in
# one folder, token-free against ../ChatOnlyMode/fake_server.py under a
# throwaway KIMI_CODE_HOME, each held to the id its own announcement
# names. The rule this replaced ("the newest new directory") is measured
# in the same run and shown to hand both runs one session.
#
# And under which name is that session then listed? Kimi keeps the first
# message as the title, SipAI's own markers in it and cut at 200
# characters; the list reads the message instead, over kimi's shapes
# (section 4) and over what the installed kimi writes (section 5).
#
# Sections 2 and 5 need kimi and python3; without them they report SKIP.
# Run it after a Kimi Code upgrade: the wire's first-message record, the
# announcement, the refusal of a caller-chosen id and `state.json`'s title
# fields are kimi's to move.
#
#   ./run.sh [source-root]
set -e
here="$(cd "$(dirname "$0")" && pwd)"
root="${1:-$here/../..}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

if ! swiftc -O -o "$out/kimidiscovery" \
  "$here/../KimiCode/Stubs.swift" \
  "$root/SipAI/Models/AttachmentInline.swift" \
  "$root/SipAI/Models/SkillModel.swift" \
  "$root/SipAI/Models/SkillModel+Antigravity.swift" \
  "$root/SipAI/Models/ShellCommands.swift" \
  "$root/SipAI/Models/AgentSession.swift" \
  "$root/SipAI/Models/AgentSessionScanner+Turns.swift" \
  "$root/SipAI/Models/AgentSessionTailer.swift" \
  "$root/SipAI/Models/AgentHomes.swift" \
  "$root/SipAI/Models/AntigravitySessions.swift" \
  "$root/SipAI/Models/AgentEventParsing.swift" \
  "$root/SipAI/Models/CodexSessions.swift" \
  "$root/SipAI/Models/CodexSessions+Homes.swift" \
  "$root/SipAI/Models/CodexRecordedTools.swift" \
  "$root/SipAI/Models/AgentLaunchOptions.swift" \
  "$root/SipAI/Models/AgentAccounts.swift" \
  "$root/SipAI/Models/KimiSessions.swift" \
  "$root/SipAI/Models/KimiEventParsing.swift" \
  "$here/main.swift" 2>"$out/build.log"; then
  cat "$out/build.log" >&2
  exit 1
fi

# Bounded: a kimi that never answers would otherwise hold the run.
perl -e 'alarm 180; exec @ARGV' "$out/kimidiscovery" "$root" "$here/../ChatOnlyMode/fake_server.py"
