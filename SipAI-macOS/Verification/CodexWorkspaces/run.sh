#!/bin/bash
# Headless check of a Codex login's ChatGPT workspaces, listed under its
# account in Settings → Agent Initialization.
#
# Nothing here is part of the app target: this directory sits outside
# SipAI/, so these files are never compiled into the product.
#
# What regresses silently here, which is why it is pinned:
#
#  * CODEX'S OWN ANSWER. `accountSession/list` (experimental) names the
#    active login and its workspaces; the one in use is the login's
#    `selectedWorkspaceAccountId`. Read wrong, the line marks a workspace
#    whose limits are not the ones shown.
#  * ONE WORKSPACE IS THE ACCOUNT ITSELF: no line. Two or more: each named
#    (a personal one has no name of Codex's), the one in use marked.
#  * NOTHING ON AN ERROR. A codex without the request answers it with an
#    error, which lists nothing — never a line in error's words.
#  * SIPAI SWITCHES NO WORKSPACE. `accountSession/switch` moves the whole
#    folder; switching is Codex's own.
#
# Section 5 reads the INSTALLED codex's own schema (`codex app-server
# generate-ts --experimental`) for the request and its answer's fields, and
# asks it the probe's two requests in one process under a throwaway
# CODEX_HOME with no login, every proxy a dead port: token-free and offline.
#
#   ./run.sh                     # this checkout
#   ./run.sh <source-root>       # another checkout
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="${1:-$here/../..}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

file="$src/SipAI/Models/CodexWorkspaces.swift"
if [ ! -f "$file" ]; then
  echo "PRE-FIX: $file does not exist — a Codex login's workspaces are not listed."
  exit 1
fi

if ! swiftc -O -o "$out/workspaces" "$file" "$here/main.swift" 2>"$out/build.log"; then
  cat "$out/build.log" >&2
  exit 1
fi

codex="$(command -v codex || true)"
schema=""
mkdir -p "$out/codex-home"
if [ -n "$codex" ]; then
  if CODEX_HOME="$out/codex-home" perl -e 'alarm 60; exec @ARGV' "$codex" app-server generate-ts --experimental \
      --out "$out/schema" >/dev/null 2>&1 </dev/null; then
    schema="$out/schema"
  fi
fi
perl -e 'alarm 120; exec @ARGV' "$out/workspaces" "$src" "$schema" "$codex" "$out/codex-home"
