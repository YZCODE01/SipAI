#!/bin/bash
# Headless check of an agent on more than one account. For now that is
# Kimi Code, which keeps its membership and an API key for each Moonshot
# platform side by side in its own config.toml, and runs each message on the
# account of the model it is sent with.
#
# Nothing here is part of the app target: this directory sits outside
# SipAI/, so these files are never compiled into the product.
#
# What regresses silently here, which is why it is pinned:
#
#  * THE LABEL. An account is called by the user's name for it, else the
#    tool's own name for its organization (never Claude Code's "<e-mail>'s
#    Organization", which is the e-mail again), else its e-mail, else the
#    tool and its number ("Kimi Code 2").
#  * WHAT KIMI CAN STILL HOLD. One membership, and one key per Moonshot
#    platform. A platform counts as taken by its API base as well as its
#    id: an older kimi wrote `moonshot-ai`. Offered twice, a second key
#    would be a provider kimi does not offer.
#  * THE ACCOUNT OF A MODEL. Kimi picks the account through the model, so
#    the chip moves the model, and the model menu lists only the account's
#    models. Read wrong, the chip names one account while the message runs
#    on another.
#  * KIMI'S OWN ADD. A key added beside another account must not take
#    kimi's default model: `--default-model` goes only to a kimi with none.
#    The added key's model is kept in SipAI, for its account.
#  * THE E-MAIL STAYS IN MEMORY. It labels an account, and never reaches a
#    file, a setting or a log.
#  * THE WIRING. The composer's chip sits left of the model chip; the Guide
#    lists the accounts and offers one more; the usage window and Settings
#    → Usage draw each account under its name; every sentence has a zh-Hans
#    value.
#
# Section 4 runs the INSTALLED kimi under a throwaway home: its own
# `provider catalog add` for both Moonshot platforms, its own `provider
# remove`, and its own server's logout beside a key (kimi_logout.py, a
# planted login), read back with the app's readers. Token-free and offline:
# adding a key calls no Moonshot API (kimi uses its built-in catalog
# snapshot), and every proxy is a dead port. Nothing of the user's is
# touched.
#
#   ./run.sh                     # this checkout
#   ./run.sh <source-root>       # another checkout
set -e
here="$(cd "$(dirname "$0")" && pwd)"
src="${1:-$here/../..}"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

models="$src/SipAI/Models"
accounts="$models/AgentAccounts.swift"
if [ ! -f "$accounts" ]; then
  echo "PRE-FIX: $accounts does not exist — an agent runs on one account only."
  exit 1
fi

# Everything the rules rest on, EXTRACTED VERBATIM, never copied: kimi's
# config readers (the app's, and the catalog's model parse) and the account
# rules over them.
{
  echo "import Foundation"
  awk '/^enum TomlScalar[ :]/, /^\}/' "$models/AgentLaunchOptions.swift"
  echo
  awk '/^struct KimiModel[ :]/, /^\}/' "$models/AgentLaunchOptions.swift"
  echo
  echo "enum KimiCatalog {"
  for fn in "nonisolated static func parseConfig(_ text: String)" \
            "nonisolated private static func modelTableAlias(_ line: String) -> String? {"; do
    awk -v sig="    ${fn}" 'index($0, sig) == 1 {inside=1} inside {print} inside && /^    \}$/ {exit}' \
      "$models/AgentLaunchOptions.swift"
    echo
  done
  echo "}"
  awk '/^enum KimiConfigProviders[ :]/, /^\}/' "$models/AgentGuide.swift"
  echo
  echo "extension KimiConfigProviders {"
  for fn in "nonisolated static func accounts(configText: String, membershipSignedIn: Bool)" \
            "nonisolated static func defaultModel(configText: String) -> String? {"; do
    awk -v sig="    ${fn}" 'index($0, sig) == 1 {inside=1} inside {print} inside && /^    \}$/ {exit}' \
      "$models/KimiConfigProviders+Accounts.swift"
    echo
  done
  echo "}"
} > "$out/Extracted.swift"
for required in "static func parseConfig(_ text: String)" "static func modelTableAlias" \
                "struct KimiModel" "enum KimiConfigProviders" \
                "static func accounts(configText: String, membershipSignedIn: Bool)" \
                "static func defaultModel(configText: String)"; do
  if ! grep -q "$required" "$out/Extracted.swift"; then
    echo "  FAIL  '$required' did not extract (the rule under test is not the one shipping)"
    exit 1
  fi
done

if ! swiftc -O -o "$out/accounts" "$out/Extracted.swift" "$accounts" "$models/KimiMembership.swift" \
  "$here/main.swift" \
  2>"$out/build.log"; then
  cat "$out/build.log" >&2
  exit 1
fi
"$out/accounts" "$src" "$here"
