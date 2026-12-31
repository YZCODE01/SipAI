// ClaudeAccountSwitch.swift
// A Claude session another sign-in began, refused on the current one.
//
// Claude Code stops before continuing a session that another account or an
// API key started, and says so in words that name the flag letting it go on
// ("… To continue on the current sign-in, add --allow-account-switch (same
// session)"). Its own terminal then offers to continue on the current
// sign-in or in a copy; under `claude -p` the words are all there is, and
// they name a flag nobody using SipAI can add. So when a claude turn ends on
// words naming that flag, the session offers the terminal's two ways out:
//
// * Continue on this account — the refused message, sent again with the
//   flag: the session goes on under the current sign-in.
// * Continue in a copy — a new session holding the conversation, made by
//   claude's own `--resume <id> --fork-session` with the refused message;
//   the session itself is left as it was.
//
// Claude names the flag in this refusal alone, which is the test: nothing
// else about the refusal's shape — a `result`, or words on stderr — is
// relied on. The rule is Foundation only, so a harness compiles it on its
// own; the runner's side and the copy are `ClaudeAccountSwitch+Runner.swift`.

import Foundation

enum ClaudeAccountSwitch {
    /// What lets claude continue a session another sign-in began.
    static let allowFlag = "--allow-account-switch"
    /// What makes claude's own copy of the session it resumes.
    static let copyFlag = "--fork-session"

    /// Whether `words` — those a claude turn failed with — are claude's
    /// refusal to continue the session on the current sign-in.
    static func refused(_ words: String?) -> Bool {
        words?.contains(allowFlag) == true
    }
}
