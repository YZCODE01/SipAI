#!/bin/bash
# Headless check of Claude Code's AUTO-COMPACT WINDOW in SipAI — the part
# of a model's context window claude works within, and compacts a little
# before it is full. On current 1M-token models claude picks a much smaller
# window by itself, so a chip that divides by the model's 1M reads a third
# full the moment claude compacts.
#
# Nothing here is part of the app target: this directory sits outside
# SipAI/, so these files are never compiled into the product.
#
# What it pins, and why each regresses silently:
#
#  * The QUESTION. No file says which window is in force; claude states it
#    when asked (`get_context_usage`, `detail: "summary"` — no request of
#    its own) on a turn's open input. Ask without `summary` and claude
#    counts every part of the context with requests of its own.
#  * The DIVISOR. The chip divides by the window claude states for the
#    selected model, before the model's whole window — claude's own
#    /context and status line count against the same window.
#  * The CHANGE. The Help card changes the window through claude's own
#    `/autocompact`, per model, never by writing claude's settings. Claude
#    answers a value it cannot use in words, as an ordinary answer, so its
#    sentence is the only thing telling a refusal from a change that landed.
#  * The GATE. An older claude takes `/autocompact` for an ordinary message
#    and sends it to the model, so nothing is asked of a claude below the
#    floor or whose --help does not list `--autocompact`.
#
# Section 7 drives the REAL claude through the stand-in endpoint
# (../ChatOnlyMode/fake_server.py) under a throwaway CLAUDE_CONFIG_DIR with a
# junk key: no token is spent, and nothing is written outside the throwaway
# folders. It reports SKIP where the installed claude has no auto-compact
# window. Run it after a Claude Code upgrade: the request, its answer's
# field names, the command and its sentences are claude's to change.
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

# Pointed at a checkout from before this feature, the subject is not there
# at all. Say so plainly instead of printing a compiler wall: an absent
# subject IS the pre-fix result.
if ! swiftc -O -o "$out/claudecontextwindow" \
  "$here/Stubs.swift" "$here/main.swift" \
  "$src/SipAI/Models/AttachmentInline.swift" \
  "$src/SipAI/Models/SkillModel.swift" \
  "$src/SipAI/Models/SkillModel+Antigravity.swift" \
  "$src/SipAI/Models/ShellCommands.swift" \
  "$src/SipAI/Models/AgentSession.swift" \
  "$src/SipAI/Models/AgentSessionScanner+Turns.swift" \
  "$src/SipAI/Models/AgentEventParsing.swift" \
  "$src/SipAI/Models/CodexSessions.swift" \
  "$src/SipAI/Models/CodexSessions+Homes.swift" \
  "$src/SipAI/Models/CodexRecordedTools.swift" \
  "$src/SipAI/Models/CodexEventParsing.swift" \
  "$src/SipAI/Models/KimiSessions.swift" \
  "$src/SipAI/Models/KimiEventParsing.swift" \
  "$src/SipAI/Models/AgentLaunchOptions.swift" \
  "$src/SipAI/Models/AgentAccounts.swift" \
  "$src/SipAI/Models/ClaudeAutoCompact.swift" \
  "$src/SipAI/Models/KimiToolPolicy.swift" \
  "$src/SipAI/Models/ConfigManager.swift" \
  "$src/SipAI/Models/ConfigManager+ClaudeAutoCompact.swift" \
  "$src/SipAI/Models/ProviderCatalog.swift" 2>"$out/build.log"; then
  if grep -q "ClaudeAutoCompact.swift\|ConfigManager+ClaudeAutoCompact.swift\|cannot find 'ClaudeAutoCompact'\|no such file" "$out/build.log"; then
    echo "PRE-FIX: this checkout has no auto-compact window to check —"
    echo "  claude's stated window, the chip's use of it and the Help card's"
    echo "  change are all absent. That is the failure this harness is for."
    exit 1
  fi
  cat "$out/build.log" >&2
  exit 1
fi
"$out/claudecontextwindow" "$src" "$here/../ChatOnlyMode/fake_server.py"
