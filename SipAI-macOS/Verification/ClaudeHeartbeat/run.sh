#!/bin/bash
# Headless check of how SipAI reads Claude Code's heartbeat files
# (`~/.claude/sessions/<pid>.json`, one per running claude) to tell whether
# a turn another process runs on a session is still running, and whether
# that process is one SipAI may stop — a terminal, another app, or a
# `claude -p` an earlier SipAI left running when it was relaunched. See the
# header of main.swift for the passes.
#
# Compiled from the SHIPPING sources, never copied: the store and the
# tailer (AgentSessionTailer.swift), the readers the tailer calls, and
# `StreamEvent` / `StreamEventKind` EXTRACTED from AgentRunner.swift, with
# ExternalTurnWatch's stubs for the app types around them. The store is
# pointed at a throwaway home through CFFIXED_USER_HOME, which Foundation's
# `~` follows: nothing here reads or writes the real ~/.claude/sessions.
#
#   ./run.sh      # all three passes; pass 3 runs the REAL claude against
#                 # ../ChatOnlyMode/fake_server.py under a throwaway
#                 # CLAUDE_CONFIG_DIR — token-free — and says SKIP when
#                 # claude is not installed
#
# Run it after a Claude Code upgrade: the heartbeat's fields and the states
# claude writes into it are claude's to change, and a failure is silent in
# the app — an orphaned run with a Stop that does nothing, a turn read as
# over while it waits on its user, a run read as finished while it holds
# its conversation for a background task.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="$(cd "$here/../.." && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

runner="$src/SipAI/Models/AgentRunner.swift"
model="$src/SipAI/Models/AgentCLIUpdates.swift"
{
  echo "import Foundation"
  awk '/^struct StreamEvent: /{f=1} f{print} f&&/^\}/{exit}' "$runner"
  awk '/^enum StreamEventKind /{f=1} f{print} f&&/^\}/{exit}' "$runner"
  # The codex catalog the readers' files reach for needs the app-server
  # client — extracted the way Verification/ExternalTurnWatch does it.
  for decl in "struct CLIVersion" "struct CLIBinaryFingerprint" "enum AgentCLIProbe" \
              "enum CodexAppServerCall" "enum CodexModelListRefresh" \
              "enum CodexConfigWrite" "extension CodexConfigRead"; do
    awk -v pat="^${decl}[ :]" '$0 ~ pat, /^\}/' "$model"
    echo
  done
} > "$out/Extracted.swift"
if ! grep -q "enum StreamEventKind" "$out/Extracted.swift"; then
  echo "could not extract StreamEvent / StreamEventKind from $runner" >&2
  exit 1
fi

if ! swiftc -O -o "$out/heartbeat" \
  "$here/../ExternalTurnWatch/Stubs.swift" "$out/Extracted.swift" "$here/main.swift" \
  "$src/SipAI/Models/AttachmentInline.swift" \
  "$src/SipAI/Models/SkillModel.swift" \
  "$src/SipAI/Models/SkillModel+Antigravity.swift" \
  "$src/SipAI/Models/ShellCommands.swift" \
  "$src/SipAI/Models/AgentSession.swift" \
  "$src/SipAI/Models/AgentSessionScanner+Turns.swift" \
  "$src/SipAI/Models/AgentEventParsing.swift" \
  "$src/SipAI/Models/AgentSessionTailer.swift" \
  "$src/SipAI/Models/AgentHomes.swift" \
  "$src/SipAI/Models/AntigravitySessions.swift" \
  "$src/SipAI/Models/CodexSessions.swift" \
  "$src/SipAI/Models/CodexSessions+Homes.swift" \
  "$src/SipAI/Models/CodexRecordedTools.swift" \
  "$src/SipAI/Models/CodexEventParsing.swift" \
  "$src/SipAI/Models/KimiSessions.swift" \
  "$src/SipAI/Models/KimiEventParsing.swift" \
  "$src/SipAI/Models/AgentLaunchOptions.swift" \
  "$src/SipAI/Models/AgentAccounts.swift" \
  "$src/SipAI/Models/KimiToolPolicy.swift" \
  "$src/SipAI/Models/ConfigManager.swift" \
  "$src/SipAI/Models/ProviderCatalog.swift" 2>"$out/build.log"; then
  cat "$out/build.log" >&2
  exit 1
fi

# Found with the real HOME, before the throwaway one takes its place.
claude_bin="$(command -v claude 2>/dev/null || true)"
for candidate in "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do
  [ -n "$claude_bin" ] && break
  [ -x "$candidate" ] && claude_bin="$candidate"
done

mkdir -p "$out/home"
CFFIXED_USER_HOME="$out/home" \
SIPAI_HB_CLAUDE="$claude_bin" \
SIPAI_HB_SERVER="$here/../ChatOnlyMode/fake_server.py" \
  "$out/heartbeat" "$out/home"
