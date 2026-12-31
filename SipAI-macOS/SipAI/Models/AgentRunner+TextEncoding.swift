import Foundation

extension AgentRunner {
    /// State the text encoding a tool, and every command it runs, starts with.
    ///
    /// An app started from Finder has no locale, where a terminal gives its
    /// shells one, and a program with none reads text byte by byte: `cut` and
    /// `sed` split a Chinese or accented character — an agent's edit then
    /// leaves a damaged file — and Ruby reads files as ASCII. With UTF-8
    /// stated, `sed` and `tr` refuse a file in an older encoding ("illegal byte
    /// sequence") as they do in a terminal; someone who would rather have bytes
    /// says so in the login shell, and that is handed on.
    ///
    /// The encoding ALONE — `LC_CTYPE`, never `LANG`, and UTF-8 always under
    /// the same name, whatever language the login shell states it with: given
    /// the language, tools write dates and messages in it, and SipAI reads some
    /// of those (claude's `/usage`). The name's `en_US` changes nothing: every
    /// UTF-8 locale of macOS has the same characters, and this one is on every
    /// Mac.
    ///
    /// It asks the login shell, as `overlayProxyVars` does, so callers await
    /// `ShellEnvironment.prepare()` first.
    nonisolated static func overlayTextEncoding(into env: inout [String: String]) {
        // In the order a program reads them.
        let names = ["LC_ALL", "LC_CTYPE", "LANG"]
        guard names.allSatisfy({ env[$0]?.isEmpty ?? true }) else { return }
        env["LC_CTYPE"] = "en_US.UTF-8"
        for name in names {
            guard let stated = ShellEnvironment.resolve(name), let isUTF8 = takesUTF8(stated) else { continue }
            if !isUTF8 { env["LC_CTYPE"] = stated }
            return
        }
    }

    /// Whether this locale reads text as UTF-8. nil for one macOS does not have
    /// — `en_US.utf8`, out of dotfiles shared with Linux — which would leave a
    /// program with no locale at all, and perl warning of it on every run.
    nonisolated private static func takesUTF8(_ name: String) -> Bool? {
        guard let locale = newlocale(LC_CTYPE_MASK, name, nil) else { return nil }
        defer { freelocale(locale) }
        // This thread's alone, and only for the call.
        let before = uselocale(locale)
        defer { uselocale(before) }
        var state = mbstate_t()
        // One character of three bytes in UTF-8, and in no other encoding.
        return mbrlen("你", 3, &state) == 3
    }
}
