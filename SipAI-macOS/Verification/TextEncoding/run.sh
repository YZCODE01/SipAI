#!/bin/bash
# TextEncoding — the text encoding the tools SipAI starts run in, and with
# them every command an agent runs.
#
# An app started from Finder has no locale at all: no LANG, LC_ALL or
# LC_CTYPE, where Terminal gives its shells one. A program with none reads
# text byte by byte: `cut` and `sed` split a Chinese or accented character, so
# an agent's edit can leave a damaged file, and Ruby reads files as ASCII. So
# SipAI states UTF-8, unless its own environment or the login shell already
# states something — in LC_CTYPE alone: with LANG the language would come too,
# and tools would write dates and messages SipAI's readers do not match.
#
# Section 1 runs the REAL `AgentRunner.buildEnvironment` (extracted, never
# copied) over the REAL ShellEnvironment, one process per case, with a
# stand-in for the login shell. Section 2 hands the result to the commands
# themselves, beside a control with no locale, and to SipAI's own approver,
# which Claude Code starts in it. Section 3 has each installed
# agent run one command, started with that environment: token-free, against
# the stand-in models the other harnesses use, in throwaway homes.
#
# Run it after an agent CLI is upgraded: one may come to state its own, as
# Codex does for the commands it runs.
#
#   ./run.sh [source-root]
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="${1:-$here/../..}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

runner="$src/SipAI/Models/AgentRunner.swift"
rule="$src/SipAI/Models/AgentRunner+TextEncoding.swift"

{
  echo "import Foundation"
  echo "enum AgentManager {"
  echo "    static let searchPaths = [\"/opt/homebrew/bin\", \"/usr/local/bin\", \"/usr/bin\", \"/bin\"]"
  echo "}"
  echo "enum AgentRunner {"
  for name in buildEnvironment stripDynamicLinkerVars overlayProxyVars; do
    awk -v pat="static func ${name}\\\\(" '$0 ~ pat {inside=1} inside {print} inside && /^    }$/ {exit}' "$runner"
    echo
  done
  echo "}"
} > "$out/Extracted.swift"
for name in buildEnvironment stripDynamicLinkerVars overlayProxyVars; do
  if ! grep -q "static func $name(" "$out/Extracted.swift"; then
    echo "  FAIL  $name did not extract — the function under test is not the one shipping"
    exit 1
  fi
done

sources=("$out/Extracted.swift" "$src/SipAI/Utilities/ShellEnvironment.swift" "$here/main.swift")
if [ -f "$rule" ]; then
  sources+=("$rule")
else
  echo "  NOTE  PRE-FIX: AgentRunner+TextEncoding.swift does not exist; the checks run on what there is"
fi
if ! swiftc -O -o "$out/textencoding" "${sources[@]}" 2>"$out/build.log"; then
  cat "$out/build.log" >&2
  exit 1
fi

# Bounded: an agent that never answers would otherwise hold the run.
perl -e 'alarm 240; exec @ARGV' "$out/textencoding" "$here" "$src"
