#!/bin/bash
# AcpLayer — the Agent Client Protocol (ACP) as SipAI speaks it, ONE layer
# for every agent it drives through ACP.
#
# ACP is how an editor drives an agent CLI as a child: JSON-RPC over the
# child's stdin and stdout, one JSON value per line. Through it an agent
# can ASK mid-turn — a permission, a plan to review, a question — where
# its one-shot headless command cannot. More than one agent speaks it, so
# the protocol half is written once (SipAI/Models/Acp.swift): the requests'
# params, the answers to a permission request, what an update carries, and
# the requests themselves. What an agent does with the protocol stays in
# its own driver (for Kimi Code, KimiAcpTurn and the rules in KimiAcp.swift).
# A second copy of the protocol in another driver is how the two drift.
#
# Section 1 asks the REAL rules (`AcpProtocol`). Section 2 drives the REAL
# client (`AcpClient`) over the REAL peer (`JSONRPCLinePeer`) against an
# agent scripted in the harness: what each request puts on the wire, what
# reaches the driver (updates, a permission request, a question form) and
# what goes back, an agent of another protocol version, a refusal in the
# agent's own words, a request it never answers, Stop. Section 3 reads the
# sources: every ACP method is spelled in Acp.swift alone (an agent's own
# method beyond the protocol stays in its driver), Kimi Code's driver
# speaks through the client, and the rules are not spelled again in Kimi
# Code's file.
#
# Token-free: no CLI is run, nothing is written outside a temp folder.
#   SIPAI_ACP_LAYER_SRC=<SipAI-macOS folder>   check another checkout
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="${SIPAI_ACP_LAYER_SRC:-$here/../..}"
m="$src/SipAI/Models"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

echo "AcpLayer — $src"

if [ ! -f "$m/Acp.swift" ]; then
  echo "  FAIL  PRE-FIX: no shared ACP layer (SipAI/Models/Acp.swift) — each ACP agent's driver spells the protocol itself"
  exit 1
fi

if ! swiftc -O -o "$out/acplayer" \
  "$m/Acp.swift" \
  "$m/ApprovalCardRules.swift" \
  "$m/AgentQuestions.swift" \
  "$m/JSONRPCLinePeer.swift" \
  "$here/main.swift" 2>"$out/build.log"; then
  cat "$out/build.log" >&2
  exit 1
fi

perl -e 'alarm 120; exec @ARGV' "$out/acplayer" "$src"
