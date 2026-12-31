// AntigravityCatalog.swift
// What the Antigravity CLI (`agy`) offers this account — its models, the
// thinking levels each model takes, its modes, and each model's context
// window — as agy itself answers them.
//
// agy keeps that list on Google's side, per account, and writes it to no
// file SipAI could read. It is in every session's own answer
// (`session/new`, `session/resume`: `models`, `modes`, `configOptions`), in
// the answer to setting one of the session's options
// (`session/set_config_option`: every option as it now stands — the levels
// on offer follow the model), and in the usage figures a turn streams
// (`usage_update`: the window). Every agy turn opens a session and states
// what its chips name, so every turn hands SipAI the list again; the chips
// offer what agy answered last, kept between launches. So does the composer's
// hint for a typed `/word`: the commands agy offered a session
// (`available_commands_update`) are kept for its folder. A session's answer
// also states the level agy opens it at, and the answer to setting a model
// the level agy puts that model at: what a turn naming no level runs at,
// which the effort menu's Default row names. Before the first message, the
// answer is asked for once from a conversation agy already keeps
// (`AntigravityAccount.readOptionsIfNeverAnswered`). Until agy has answered
// once — on a Mac where agy keeps no conversation yet, until the first
// message — the model chip offers Default alone and there is no thinking
// chip: agy refuses a level it does not offer for a model, and refused, the
// turn ends there.
//
// The rules are pure and Foundation only, so the harness compiles them on
// their own; `AntigravityCatalog` is the MainActor copy the chips observe.

import Foundation

/// A value agy offers for one of the session's options, under agy's name.
struct AntigravityOption: Codable, Equatable {
    let value: String
    let name: String
}

/// One of agy's modes, under its name and in its words.
struct AntigravityModeOption: Codable, Equatable {
    let id: String
    let name: String
    let description: String
}

/// What one of agy's answers says about the session's options. A field is
/// nil when the answer does not carry it.
struct AntigravitySessionOptions: Equatable {
    /// The models agy offers (`configOptions` `model`), in agy's order.
    var models: [AntigravityOption]?
    /// The model the session is on now.
    var model: String?
    /// The thinking levels agy offers for that model (`thought_level`).
    var levels: [AntigravityOption]?
    /// The modes agy offers this account (`modes.availableModes`).
    var modes: [AntigravityModeOption]?
    /// The thinking level the session is at now (`thought_level`'s current
    /// value).
    var level: String?

    init(models: [AntigravityOption]? = nil, model: String? = nil,
         levels: [AntigravityOption]? = nil, modes: [AntigravityModeOption]? = nil, level: String? = nil) {
        self.models = models
        self.model = model
        self.levels = levels
        self.modes = modes
        self.level = level
    }

    /// The options a session's answer, or an option's, carries.
    init(answer: [String: Any]) {
        for case let option as [String: Any] in answer["configOptions"] as? [Any] ?? [] {
            let values = Self.values(of: option)
            let current = (option["currentValue"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            switch option["id"] as? String {
            case AntigravityAcp.modelOption:
                models = values
                model = current
            case AntigravityAcp.thinkingLevelOption:
                levels = values
                level = current
            default:
                break
            }
        }
        if let available = (answer["modes"] as? [String: Any])?["availableModes"] as? [Any] {
            modes = available.compactMap { raw -> AntigravityModeOption? in
                guard let mode = raw as? [String: Any], let id = mode["id"] as? String, !id.isEmpty
                else { return nil }
                let name = (mode["name"] as? String) ?? id
                let description = (mode["description"] as? String) ?? ""
                return AntigravityModeOption(id: id, name: name, description: description)
            }
        }
    }

    private static func values(of option: [String: Any]) -> [AntigravityOption]? {
        guard let raw = option["options"] as? [Any] else { return nil }
        return raw.compactMap { entry -> AntigravityOption? in
            guard let fields = entry as? [String: Any],
                  let value = fields["value"] as? String, !value.isEmpty
            else { return nil }
            return AntigravityOption(value: value, name: (fields["name"] as? String) ?? value)
        }
    }
}

/// The commands agy offered a session, for the session's folder: its own
/// commands and the skills it finds there, which differ from folder to folder.
struct AntigravityFolderCommands: Codable, Equatable {
    let folder: String
    let names: [String]
}

/// What SipAI keeps of agy's answers.
struct AntigravityCatalogState: Codable, Equatable {
    var models: [AntigravityOption] = []
    /// The model agy opens a session in — what a turn on Default runs. A
    /// session's answer names it before anything is set: agy keeps no model
    /// from one process to the next.
    var defaultModel: String?
    /// Each model's thinking levels, as agy offered them for it.
    var levels: [String: [AntigravityOption]] = [:]
    /// The level each model runs at when a turn names none: the level agy
    /// opens a session at, for the model it opens in, and the level agy puts
    /// a model at when a turn sets it — before any level is set, which is
    /// how a turn on that model and Default's level runs.
    var defaultLevels: [String: String] = [:]
    var modes: [AntigravityModeOption] = []
    /// Each model's context window, as agy reported it in a turn.
    var windows: [String: Int] = [:]
    /// The commands agy offered, per folder, the folder answered last first.
    var commandFolders: [AntigravityFolderCommands] = []

    /// How many folders' commands are kept.
    static let commandFoldersKept = 30

    enum CodingKeys: String, CodingKey {
        case models, defaultModel, levels, defaultLevels, modes, windows, commandFolders
    }

    /// One answer folded in: a session's own answer (`opening`), before the
    /// turn has set anything — the model it names is agy's default — or the
    /// answer to setting the session's model. Both state the level a turn
    /// naming none runs at; the answer to setting the level states the
    /// level the turn picked, and folded in here it would be named as the
    /// model's default. A list of models replaces the one kept, and drops
    /// what was kept for a model agy no longer offers.
    mutating func learn(_ options: AntigravitySessionOptions, opening: Bool) {
        if let models = options.models, !models.isEmpty {
            self.models = models
            let offered = Set(models.map(\.value))
            levels = levels.filter { offered.contains($0.key) }
            defaultLevels = defaultLevels.filter { offered.contains($0.key) }
            windows = windows.filter { offered.contains($0.key) }
            if let kept = defaultModel, !offered.contains(kept) { defaultModel = nil }
        }
        if opening, let model = options.model { defaultModel = model }
        if let model = options.model, let levels = options.levels {
            self.levels[model] = levels
        }
        if let model = options.model, let level = options.level { defaultLevels[model] = level }
        if let modes = options.modes, !modes.isEmpty { self.modes = modes }
    }

    mutating func learnWindow(_ size: Int, model: String?) {
        guard size > 0, let model = model ?? defaultModel else { return }
        windows[model] = size
    }

    /// The model a turn runs: the pick, else agy's default.
    func model(forPick pick: String?) -> String? {
        if let pick, !pick.isEmpty { return pick }
        return defaultModel
    }

    /// The thinking levels of the model a turn runs, fast → deep in agy's
    /// order, or nil while agy has not said.
    func levels(forPick pick: String?) -> [AntigravityOption]? {
        model(forPick: pick).flatMap { levels[$0] }
    }

    /// The level a turn runs its model at when its chip names no level: nil
    /// while agy has not said, and for a level agy does not offer that
    /// model, which no turn could be put at.
    func defaultLevel(forPick pick: String?) -> String? {
        guard let model = model(forPick: pick), let level = defaultLevels[model],
              levels[model]?.contains(where: { $0.value == level }) == true
        else { return nil }
        return level
    }

    func name(forModel value: String) -> String? {
        models.first { $0.value == value }?.name
    }

    /// The window agy stated for the model a record names. A record names
    /// the model with its level (`gemini-3.8-flash-low`: agy's own id for a
    /// model at a level), so the id is joined on agy's own words alone — a
    /// model it offers and one of that model's levels — never by guessing
    /// where a name ends.
    func window(forModelId id: String) -> Int? {
        if let window = windows[id] { return window }
        for (model, offered) in levels {
            for level in offered where id == model + "-" + level.value {
                return windows[model]
            }
        }
        return nil
    }

    /// Whether agy offers this account the mode `id`: nil while no session's
    /// answer has said.
    func offersMode(_ id: String) -> Bool? {
        modes.isEmpty ? nil : modes.contains { $0.id == id }
    }

    /// The commands agy offered a session in `folder`, replacing what was
    /// kept for it.
    mutating func learnCommands(_ names: [String], folder: String) {
        commandFolders.removeAll { $0.folder == folder }
        commandFolders.insert(AntigravityFolderCommands(folder: folder, names: names), at: 0)
        if commandFolders.count > Self.commandFoldersKept {
            commandFolders.removeLast(commandFolders.count - Self.commandFoldersKept)
        }
    }

    /// What agy last offered a session in `folder`: nil where it has not said.
    func commands(forFolder folder: String) -> [String]? {
        commandFolders.first { $0.folder == folder }?.names
    }
}

extension AntigravityCatalogState {
    /// Every field read when it is there: a copy kept before a field existed
    /// keeps the rest — a strict read would fail whole, and the chips would
    /// offer Default alone until agy answered again.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        models = try values.decodeIfPresent([AntigravityOption].self, forKey: .models) ?? []
        defaultModel = try values.decodeIfPresent(String.self, forKey: .defaultModel)
        levels = try values.decodeIfPresent([String: [AntigravityOption]].self, forKey: .levels) ?? [:]
        defaultLevels = try values.decodeIfPresent([String: String].self, forKey: .defaultLevels) ?? [:]
        modes = try values.decodeIfPresent([AntigravityModeOption].self, forKey: .modes) ?? []
        windows = try values.decodeIfPresent([String: Int].self, forKey: .windows) ?? [:]
        commandFolders = try values.decodeIfPresent([AntigravityFolderCommands].self, forKey: .commandFolders) ?? []
    }
}

/// The copy the chips read. Learned on the main actor from the driver's own
/// answers (`AntigravityAcpTurn`), kept in UserDefaults — Mac-only state,
/// cleared by a factory reset.
@MainActor
final class AntigravityCatalog: ObservableObject {
    static let shared = AntigravityCatalog()

    static let defaultsKey = "antigravitySessionOptions"
    /// Where the copy is kept. A harness points this at a throwaway suite so
    /// a headless run never writes the real defaults.
    static var defaults: UserDefaults = .standard

    @Published private(set) var state: AntigravityCatalogState

    private init() {
        state = Self.load()
    }

    /// A session's answer, or the answer to setting one of its options.
    func learn(answer: [String: Any], opening: Bool) {
        var next = state
        next.learn(AntigravitySessionOptions(answer: answer), opening: opening)
        store(next)
    }

    /// The window agy reported for the model a turn ran (nil: agy's default).
    func learnWindow(_ size: Int, model: String?) {
        var next = state
        next.learnWindow(size, model: model)
        store(next)
    }

    /// The commands agy offered a session in `folder`.
    func learnCommands(_ names: [String], folder: String) {
        var next = state
        next.learnCommands(names, folder: folder)
        store(next)
    }

    /// Factory reset: the defaults key is wiped by the caller; the copy in
    /// memory goes with it.
    func forget() {
        if state != AntigravityCatalogState() { state = AntigravityCatalogState() }
    }

    private func store(_ next: AntigravityCatalogState) {
        guard next != state else { return }
        state = next
        if let data = try? JSONEncoder().encode(next) {
            Self.defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    private static func load() -> AntigravityCatalogState {
        guard let data = defaults.data(forKey: defaultsKey),
              let state = try? JSONDecoder().decode(AntigravityCatalogState.self, from: data)
        else { return AntigravityCatalogState() }
        return state
    }
}
