#!/bin/bash
# Headless check of a second Claude Code or Codex account: a folder of its
# own next to the tool's (~/.claude-2, ~/.codex-2), named through the tool's
# own variable (CLAUDE_CONFIG_DIR, CODEX_HOME), so a terminal reaches it the
# same way.
#
# Nothing here is part of the app target: this directory sits outside
# SipAI/, so these files are never compiled into the product.
#
# What regresses silently here, which is why it is pinned:
#
#  * THE FOLDER. Another account's folder sits next to the tool's own, and
#    a turn on it names it through the tool's own variable; the tool's own
#    folder adds nothing to a child's environment. Got wrong, a session
#    runs on the other account with nothing on screen saying so.
#  * A SESSION'S ACCOUNT IS ITS FILE'S FOLDER. A transcript in ~/.claude-2
#    is account 2, resumed, forked, rewound and deleted there; a folder that
#    only starts like one (~/.claude-2x) is not.
#  * THE NEXT FOLDER. The lowest free number from 2; a folder SipAI made for
#    a sign-in that did not finish is taken again, and a folder holding
#    something SipAI did not put there never is.
#  * SIGNED IN ANYWHERE IS SIGNED IN. The agent stays listed while any of
#    its folders is signed in, and a new session never starts on a folder
#    known to be signed out. A folder's files caught mid-write sign nobody
#    out: an unreadable read keeps the last answer, and a sign-out is taken
#    on the second reading.
#  * A SESSION STARTS WHERE IT SAYS. A scheduled run keeps the account its
#    task names, signed in or not — never another; a first message edited
#    into a new session starts on its session's account; a new session's
#    chip names its runner's account once the first message has gone.
#  * EVERY ACCOUNT IS SHOWN. The usage icon shows for a plan in another
#    account's folder alone; an account on a key is listed under the last
#    plan card; Settings → Usage words a key's line by its own folder.
#  * A TASK NAMES ITS ACCOUNT. `account: ~/.codex-2`, written only for such
#    a folder, read back as that account; a run on a folder SipAI no longer
#    records is refused with words.
#  * THE LABEL. A workspace name two of an agent's accounts share names
#    neither; the e-mail does.
#  * THE E-MAIL STAYS IN MEMORY, and every sentence has a zh-Hans value.
#
# Section L runs the REAL claude and codex, each in a second account's
# folder of a THROWAWAY home (CFFIXED_USER_HOME for this process, HOME for
# the children), answered by ../ChatOnlyMode/fake_server.py — token-free —
# and reads their sessions back with the app's own scanners: each lands in
# its account's folder, reads as that account, and leaves the tool's own
# folder alone. Nothing of the user's is touched.
#
#   ./run.sh                     # this checkout
#   ./run.sh <source-root>       # another checkout
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="${1:-$here/../..}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

models="$src/SipAI/Models"
if [ ! -f "$models/AgentHomes.swift" ]; then
  echo "PRE-FIX: $models/AgentHomes.swift does not exist — Claude Code and Codex run on one account only."
  exit 1
fi

# The rules under test, EXTRACTED VERBATIM where the file around them needs
# the app: the account kinds, the presence verdict, and a folder's sign-in
# after a fresh read of its files.
{
  echo "import Foundation"
  awk '/^enum PlanAccountKind[ :]/, /^\}/' "$models/PlanUsage.swift"
  echo
  echo "enum AgentHomeAccounts {"
  for fn in "nonisolated static func presenceVerdict(" "nonisolated static func settled("; do
    awk -v sig="    ${fn}" \
      'index($0, sig) == 1 {inside=1} inside {print} inside && /^    \}$/ {exit}' "$models/AgentHomeAccounts.swift"
    echo
  done
  echo "}"
  echo "enum CodexSessionScanner {}"
} > "$out/Extracted.swift"
for required in "enum PlanAccountKind" "static func presenceVerdict(" "static func settled("; do
  if ! grep -q "$required" "$out/Extracted.swift"; then
    echo "  FAIL  '$required' did not extract (the rule under test is not the one shipping)"
    exit 1
  fi
done

echo "Rules"
if ! swiftc -O -o "$out/rules" "$out/Extracted.swift" "$models/AgentHomes.swift" \
  "$models/AgentAccounts.swift" "$models/CodexSessions+Homes.swift" \
  "$models/ScheduledTaskDefinition.swift" "$models/ScheduledTaskCreator.swift" \
  "$here/main.swift" 2>"$out/build.log"; then
  cat "$out/build.log" >&2
  exit 1
fi
status=0
"$out/rules" "$src" || status=1

echo
echo "L. The real tools, in a throwaway home"
if ! swiftc -O -o "$out/live" \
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
  "$here/Live/main.swift" 2>"$out/live-build.log"; then
  cat "$out/live-build.log" >&2
  exit 1
fi
mkdir -p "$out/home"
env -u CLAUDE_CONFIG_DIR -u CODEX_HOME CFFIXED_USER_HOME="$out/home" \
  perl -e 'alarm 300; exec @ARGV' "$out/live" "$here/../ChatOnlyMode/fake_server.py" || status=1
exit $status
