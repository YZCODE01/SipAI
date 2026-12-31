#!/bin/bash
# Headless check of Claude Code's MODEL SWITCH in SipAI. When a model's
# safeguards refuse a message, claude runs the turn again on a fallback
# model (Fable 5.2 → Opus 4.8) and keeps it for the rest of the session
# (`system` `model_refusal_fallback`, `scope: "session"`); its terminal
# says so, and a resume restores the switched model — unless the command
# line names one.
#
# Nothing here is part of the app target: this directory sits outside
# SipAI/, so these files are never compiled into the product.
#
# What it pins, and why each regresses silently:
#
#  * CLAUDE'S WORDS. The switch, a switch for one turn and claude's own
#    informational lines are drawn as notices, live and on reopen alike.
#    Dropped, the model changes under a chip that still names the old one.
#  * WHAT CLAUDE TAKES BACK. The refused partial reply claude streamed and
#    then retracted leaves the screen, as it leaves claude's (it never
#    reaches the transcript): left, the live turn shows a reply a reopen
#    does not.
#  * THE SWITCH HOLDS. While the user has picked no model since, a send
#    names none and claude's own resume runs the model it switched to;
#    naming the pick again sends every message back to the model that
#    refused, which refuses again — each message pays it. A pick of Default
#    names the configured default, since claude's resume would restore the
#    switched model and `default` passes over the settings' `model`.
#  * A BRANCH does not inherit the switch: the copied record is marked
#    `neutralizedByFork`, as claude's own fork marks it.
#
# Section 9 drives the REAL claude through the stand-in endpoint
# (../ChatOnlyMode/fake_server.py --refuse-model) under a throwaway
# CLAUDE_CONFIG_DIR with a junk key: no token is spent. It reports SKIP
# where no claude is installed. Run it after a Claude Code upgrade: the
# record, its fields, its notice and the resume rule are claude's to change.
#
#   ./run.sh                 # this checkout
#   ./run.sh <source-root>   # another checkout, e.g. to watch it fail
#
# Optional: SIPAI_CLAUDE_BINARY=<path to a claude executable>; otherwise the
# one at ~/.local/bin/claude is used.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="${1:-$here/../..}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

if [ -z "$SIPAI_CLAUDE_BINARY" ] && [ -f "$HOME/.local/bin/claude" ]; then
  export SIPAI_CLAUDE_BINARY="$HOME/.local/bin/claude"
fi

if ! swiftc -O -o "$out/claudemodelswitch" \
  "$here/Stubs.swift" "$here/main.swift" \
  "$src/SipAI/Models/AttachmentInline.swift" \
  "$src/SipAI/Models/SkillModel.swift" \
  "$src/SipAI/Models/SkillModel+Antigravity.swift" \
  "$src/SipAI/Models/ShellCommands.swift" \
  "$src/SipAI/Models/AgentSession.swift" \
  "$src/SipAI/Models/AgentSessionScanner+Turns.swift" \
  "$src/SipAI/Models/AgentEventParsing.swift" \
  "$src/SipAI/Models/AgentSessionFork.swift" \
  "$src/SipAI/Models/CodexSessions.swift" \
  "$src/SipAI/Models/CodexSessions+Homes.swift" \
  "$src/SipAI/Models/CodexRecordedTools.swift" \
  "$src/SipAI/Models/CodexEventParsing.swift" \
  "$src/SipAI/Models/KimiSessions.swift" \
  "$src/SipAI/Models/KimiEventParsing.swift" \
  "$src/SipAI/Models/AgentLaunchOptions.swift" \
  "$src/SipAI/Models/AgentAccounts.swift" \
  "$src/SipAI/Models/ClaudeModelSwitch.swift" \
  "$src/SipAI/Models/KimiToolPolicy.swift" \
  "$src/SipAI/Models/ConfigManager.swift" \
  "$src/SipAI/Models/ConfigManager+ClaudeModelSwitch.swift" \
  "$src/SipAI/Models/ProviderCatalog.swift" 2>"$out/build.log"; then
  if grep -q "ClaudeModelSwitch.swift\|cannot find 'ClaudeModelSwitch'\|no such file\|claudeNotice\|claudeFollowsModelSwitch" "$out/build.log"; then
    echo "PRE-FIX: this checkout has no model switch to check — claude's"
    echo "  notices, the retraction, the switch holding and the branch's"
    echo "  neutralized record are all absent. That is the failure this"
    echo "  harness is for."
    exit 1
  fi
  cat "$out/build.log" >&2
  exit 1
fi
"$out/claudemodelswitch" "$src" "$here/../ChatOnlyMode/fake_server.py"
