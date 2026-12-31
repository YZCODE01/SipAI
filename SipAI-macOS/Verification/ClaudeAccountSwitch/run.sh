#!/bin/bash
# Headless check of the way out of Claude Code's refusal to continue a session
# another account or an API key began (`ClaudeAccountSwitch`).
#
# Nothing here is part of the app target: this directory sits outside SipAI/,
# so these files are never compiled into the product.
#
# Claude stops such a session's next message on the current sign-in, in words
# naming the flag that lets it go on; the refusal itself needs two sign-ins and
# a rollout of Anthropic's, so it is not staged here. What is checked:
#
#  1. The rule over claude's own words, read off the installed claude: the
#     sentence that names the flag is a refusal, the others are not.
#  2. The real claude, through the stand-in endpoint in ../ChatOnlyMode under
#     a throwaway config and a junk key (token-free): its --help lists both
#     flags, a resume carrying the flag runs, claude's own copy (`--resume
#     <id> --fork-session`) is a new session holding the conversation, the
#     session itself untouched, and a copy made from an earlier entry
#     (`--resume-session-at`) leaves out the turns below it.
#  3. The wiring, read off the sources: the runner keeps the refused message
#     no longer than its turn and offers it, both sends carry what they must
#     and nothing saves either, and the row is drawn only once the turn is
#     over, with the cards' own buttons.
#
# What the copy's page then shows — the copied conversation above its own
# message — is ../TranscriptReopen's.
#
# Run it after a Claude Code upgrade: the flag, the copy and the words are
# claude's to change.
#
#   ./run.sh                 # this checkout
#   ./run.sh <source-root>   # another checkout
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
if ! swiftc -O -o "$out/accountswitch" "$here/main.swift" \
  "$src/SipAI/Models/ClaudeAccountSwitch.swift" 2>"$out/build.log"; then
  if grep -q "ClaudeAccountSwitch.swift\|cannot find 'ClaudeAccountSwitch'" "$out/build.log"; then
    echo "PRE-FIX: this checkout has no way out of claude's refusal to continue a"
    echo "  session another sign-in began."
    exit 1
  fi
  cat "$out/build.log" >&2
  exit 1
fi
"$out/accountswitch" "$src" "$here/../ChatOnlyMode/fake_server.py"
