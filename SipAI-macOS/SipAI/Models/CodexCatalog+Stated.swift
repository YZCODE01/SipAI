// CodexCatalog+Stated.swift
// What a resumed `codex exec` names for the chips left on Default.
//
// A thread keeps the model and the effort its last turn ran, and from
// 0.178 `codex exec resume` runs them again unless the command names
// others. (An older codex went back to the config's by itself.) So a value
// the chip leaves on Default is named, as an app-server turn names it
// (`CodexAppServer.turnSettings`): left out, a message under a chip reading
// Default runs whatever the message before it picked.

import Foundation

extension CodexCatalog {
    /// `options` with the model and the effort a send in `folder` runs on
    /// Default named. A pick stands, and what SipAI has not read yet stays
    /// unnamed. For a session in codex's own folder: this catalog reads
    /// that folder's config and no other account's, so the caller names
    /// nothing for a session kept elsewhere. A model named here that the
    /// thread is not on is a switch, and codex has the old model sum the
    /// conversation up before it.
    func stating(_ options: AgentLaunchOptions, folder: String) -> AgentLaunchOptions {
        // `persistent` keeps a task going until codex ends it, which a Chat
        // only message never asks for: a config that names it leaves such a
        // message the model's own level. It is named all the same, since
        // with none named codex repeats the thread's last.
        func asked(_ level: String?) -> String? { options.chatOnly && level == "persistent" ? nil : level }
        let settings = CodexAppServer.turnSettings(
            model: options.model, effort: asked(options.effort),
            folderModel: turnDefaultModel(forFolder: folder),
            folderEffort: asked(configuredEffort(forFolder: folder)),
            modelDefaultEffort: { modelDefaultEffort(forModel: $0) },
            serviceTier: nil)
        var stated = options
        stated.model = settings.model
        stated.effort = settings.effort
        return stated
    }
}
