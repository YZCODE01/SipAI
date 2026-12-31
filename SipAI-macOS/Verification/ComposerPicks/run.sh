#!/bin/bash
# The composer's chips: a pick is saved where it is made, and SipAI's own
# updates of the chips are never saved as one. See Structural/main.swift
# for the hazard and the shape that cannot have it.
#
#   ./run.sh [source-root]      (default: this checkout's SipAI-macOS)
#
# 1. Structural — reads AgentSessionView.swift.
# 2. The real page — every app source compiled into one test program (the
#    app's `@main` dropped and `ConfigManager` unsealed in that copy, so the
#    saves can be counted), the session page hosted in an offscreen window
#    under a throwaway home, and a stand-in claude (stand-in-claude.sh) that
#    starts a turn and keeps it running; the chips are pressed through
#    accessibility, as an assistive client presses them. No model is
#    called. SipAI links Sparkle, so this pass needs Sparkle's framework:
#    the copy Xcode resolved for the project (build it once), or
#    $SIPAI_SPARKLE_FRAMEWORK (its macos-arm64_x86_64 slice); without one it
#    says SKIP. On appearing the composer asks each installed agent CLI for
#    its models, as the app does — an installed codex answers from the
#    throwaway home too. Codex's `/persistent` is typed on a Codex session
#    planted there, with a made-up sign-in and a model list of one model;
#    where no codex is installed, stand-in-codex.sh answers for its version.
#    On the same session, Codex's Ask for approval is picked in the mode menu,
#    and Plan from it (a codex that offers it, else SKIP).
#    That session's folder goes in ~/Library/Caches and is removed on the
#    way out: the app lists no session whose folder is in a temp folder.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "${1:-$here/../..}" && pwd)"
out="$(mktemp -d)"
# The throwaway home's path is kept SHORT on purpose: the app's approver
# socket lives under it, and macOS refuses a socket path past 104 bytes.
home="$(mktemp -d /tmp/cpk.XXXXXX)"
mkdir -p "$HOME/Library/Caches"
work="$(mktemp -d "$HOME/Library/Caches/sipai-cpk.XXXXXX")"
bundle_id="com.sipai.harness.composerpicks"
cleanup() {
  # A turn's stand-in waits as `sleep` (it execs), so it is stopped by the
  # pid it wrote down — and only while that pid is still the stand-in's.
  if [ -f "$home/stand-in.pids" ]; then
    while read -r p; do
      [ "$(ps -o command= -p "$p" 2>/dev/null)" = "sleep 600" ] && kill "$p" 2>/dev/null
    done < "$home/stand-in.pids"
  fi
  rm -rf "$out" "$home" "$work"
  defaults delete "$bundle_id" >/dev/null 2>&1
}
trap cleanup EXIT
status=0

swiftc -swift-version 5 -o "$out/structural" "$here/Structural/main.swift" || exit 1
"$out/structural" "$root" || status=1

fw="${SIPAI_SPARKLE_FRAMEWORK:-$(ls -d ~/Library/Developer/Xcode/DerivedData/SipAI-*/SourcePackages/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64 2>/dev/null | head -1)}"
if [ -z "$fw" ] || [ ! -d "$fw/Sparkle.framework" ]; then
  echo "  SKIP the real page — no Sparkle framework (build the project in Xcode once, or set SIPAI_SPARKLE_FRAMEWORK)"
  exit $status
fi

src="$out/src"
mkdir -p "$src"
cp -R "$root/SipAI/." "$src/"
if ! grep -q '^@main$' "$src/SipAIApp.swift"; then
  echo "  FAIL SipAIApp.swift has no '@main' line to drop — the copy below is not the app's code"
  exit 1
fi
sed -i '' 's/^@main$//' "$src/SipAIApp.swift"
sealed='^final class ConfigManager: ObservableObject {$'
if ! grep -q "$sealed" "$src/Models/ConfigManager.swift"; then
  echo "  FAIL 'final class ConfigManager: ObservableObject {' not found — the saves could not be counted"
  exit 1
fi
sed -i '' "s/$sealed/class ConfigManager: ObservableObject {/" "$src/Models/ConfigManager.swift"

app="$out/ComposerPicks.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$src/Resources/approver.py" "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle_id</string>
<key>CFBundleExecutable</key><string>ComposerPicks</string>
<key>CFBundleName</key><string>ComposerPicks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
files=()
while IFS= read -r -d '' f; do files+=("$f"); done < <(find "$src" -name '*.swift' -print0)
# The app reads codex's compressed rollouts through a bundled C decoder,
# handed to Swift by the bridging header: both go into the build, as Xcode
# builds them.
objc=()
if [ -f "$src/SipAI-Bridging-Header.h" ]; then
  xcrun clang -O2 -std=gnu17 -c "$src/Vendor/zstd/sipai_zstd.c" -o "$out/zstd.o" || exit 1
  objc=(-import-objc-header "$src/SipAI-Bridging-Header.h" "$out/zstd.o")
fi
echo "compiling the app's ${#files[@]} sources with the replay (about a minute)"
if ! swiftc -swift-version 5 -D DEBUG -Onone -target "$(uname -m)-apple-macos15.0" \
     -F "$fw" -framework Sparkle -Xlinker -rpath -Xlinker "$fw" \
     -o "$app/Contents/MacOS/ComposerPicks" "${files[@]}" ${objc[@]+"${objc[@]}"} \
     "$here/Page/main.swift" "$here/Page/PersistentPage.swift" "$here/Page/AskForApprovalPage.swift" \
     2> "$out/build.err"; then
  grep -E 'error' "$out/build.err" | head -10
  echo "  FAIL the app's sources did not compile with the replay"
  exit 1
fi

mkdir -p "$home/.local/bin" "$home/proj"
cp "$here/stand-in-claude.sh" "$home/.local/bin/claude"
chmod +x "$home/.local/bin/claude"
# A made-up claude.ai login, so the app counts the stand-in as signed in.
printf '%s' '{"oauthAccount":{"accountUuid":"00000000-0000-4000-8000-000000000001","emailAddress":"example-user@example.com","organizationUuid":"00000000-0000-4000-8000-000000000002","billingType":"stripe_subscription","organizationType":"claude_max"},"hasCompletedOnboarding":true}' \
  > "$home/.claude.json"

# Codex: a made-up API key, one model that offers Persistent, and a session.
# Its config names a provider on a port nothing listens on, so a message
# sent by mistake would reach no model.
cp "$here/stand-in-codex.sh" "$home/.local/bin/codex"
chmod +x "$home/.local/bin/codex"
rollouts="$home/.codex/sessions/2026/01/02"
mkdir -p "$rollouts" "$work/proj"
printf '%s' '{"auth_mode":"apikey","OPENAI_API_KEY":"made-up"}' > "$home/.codex/auth.json"
cat > "$home/.codex/config.toml" <<'TOML'
model = "gpt-6.3-astra"
model_provider = "nowhere"
[model_providers.nowhere]
name = "nowhere"
base_url = "http://127.0.0.1:9/v1"
TOML
levels=""
for level in low medium high persistent; do
  levels="$levels${levels:+,}{\"effort\":\"$level\",\"description\":\"$level\"}"
done
printf '{"client_version":"0.179.0","fetched_at":"2026-01-02T03:04:05Z","models":[{"slug":"gpt-6.3-astra","display_name":"GPT-6.3-Astra","visibility":"list","priority":1,"context_window":272000,"effective_context_window_percent":95,"default_reasoning_level":"medium","supported_reasoning_levels":[%s]}]}' \
  "$levels" > "$home/.codex/models_cache.json"
codex_session="$rollouts/rollout-2026-01-02T03-04-05-019a0000-0000-7000-8000-0000000000a1.jsonl"
{
  printf '{"timestamp":"2026-01-02T03:04:05.000Z","type":"session_meta","payload":{"id":"019a0000-0000-7000-8000-0000000000a1","timestamp":"2026-01-02T03:04:05.000Z","cwd":"%s","originator":"codex_exec","cli_version":"0.179.0","source":"exec"}}\n' "$work/proj"
  printf '{"timestamp":"2026-01-02T03:04:06.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1"}}\n'
  printf '{"timestamp":"2026-01-02T03:04:06.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"look at the build"}]}}\n'
  printf '{"timestamp":"2026-01-02T03:04:07.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"It builds."}]}}\n'
  printf '{"timestamp":"2026-01-02T03:04:07.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-1"}}\n'
} > "$codex_session"

# Foundation reads its home from CFFIXED_USER_HOME (it ignores HOME); the
# children the app starts read HOME.
HOME="$home" CFFIXED_USER_HOME="$home" "$app/Contents/MacOS/ComposerPicks" \
  "$home" "$codex_session" "$work/proj" &
pid=$!
( sleep 150; kill -9 "$pid" 2>/dev/null ) >/dev/null 2>&1 &
watchdog=$!
disown "$watchdog"
wait "$pid" || status=1
kill "$watchdog" 2>/dev/null
exit $status
