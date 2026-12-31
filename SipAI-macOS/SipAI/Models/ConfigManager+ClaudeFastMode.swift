import Foundation

/// Claude's fast mode, asked for on the model a send RUNS rather than on the
/// word its chip shows.
extension ConfigManager {
    /// `options` as a claude send carries them: without the fast-mode
    /// request where the model the send runs is the one Anthropic ended fast
    /// mode for (`ClaudeModelCatalog.fastModeRetired`), however the chip
    /// names it — a Default claude's settings point there, a family's word
    /// under an override. `AgentLaunchOptions.flags` sees the chip's own word
    /// alone, and the switch, which is judged on the model, already reads
    /// off: asked for regardless, the API answers the message with an error.
    /// `configuredDefault` is the folder's
    /// (`ClaudeModelCatalog.configuredDefaultModel`), as the pickers read it.
    /// A send that follows claude's own switch of the session is left as it
    /// is: the model that runs is the switched one, which the caller knows.
    func claudeSendOptions(_ options: AgentLaunchOptions, configuredDefault: String?) -> AgentLaunchOptions {
        guard options.fastMode, !options.claudeFollowsModelSwitch else { return options }
        // `default` on the command line is claude's own default, which
        // passes over the model its settings configure.
        let namesOwnDefault = options.claudeDefaultModel == "default"
        let configured = namesOwnDefault ? nil : configuredDefault
        let runs = resolvedClaudeModelId(picked: options.model, configuredDefault: configured)
        guard runs?.lowercased().contains(ClaudeModelCatalog.fastModeRetired) == true else {
            return options
        }
        var sent = options
        sent.fastMode = false
        return sent
    }
}
