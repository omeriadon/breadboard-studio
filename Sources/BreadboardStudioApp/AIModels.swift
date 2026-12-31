import Foundation

/// A model the user can pick, and the reasoning effort levels it accepts.
public struct AIModelOption: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var efforts: [String]

    public init(id: String, name: String, efforts: [String] = []) {
        self.id = id
        self.name = name
        self.efforts = efforts
    }
}

/// The models each provider offers. Codex, Antigravity and Ollama are asked; Claude Code has no
/// listing command, so its models are kept here, from
/// https://code.claude.com/docs/en/model-config
enum AIModelCatalog {
    private static let allLevels = ["low", "medium", "high", "xhigh", "max"]
    private static let noExtraHigh = ["low", "medium", "high", "max"]

    static let claude: [AIModelOption] = [
        AIModelOption(id: "claude-fable-5-2", name: "Fable 5.2", efforts: allLevels),
        AIModelOption(id: "claude-opus-5-6", name: "Opus 5.6", efforts: allLevels),
        AIModelOption(id: "claude-sonnet-5-6", name: "Sonnet 5.6", efforts: allLevels),
        AIModelOption(id: "claude-haiku-5-5", name: "Haiku 5.5", efforts: allLevels),
        AIModelOption(id: "claude-fable-5-1", name: "Fable 5.1", efforts: allLevels),
        AIModelOption(id: "claude-opus-5-5", name: "Opus 5.5", efforts: allLevels),
        AIModelOption(id: "claude-sonnet-5-5", name: "Sonnet 5.5", efforts: allLevels),
        AIModelOption(id: "claude-opus-5", name: "Opus 5", efforts: allLevels),
        AIModelOption(id: "claude-sonnet-5", name: "Sonnet 5", efforts: allLevels),
        AIModelOption(id: "claude-opus-4-8", name: "Opus 4.8", efforts: allLevels),
        AIModelOption(id: "claude-opus-4-6", name: "Opus 4.6", efforts: noExtraHigh),
        AIModelOption(id: "claude-sonnet-4-6", name: "Sonnet 4.6", efforts: noExtraHigh),
        AIModelOption(id: "claude-haiku-4-5", name: "Haiku 4.5"),
    ]

    /// Used until Codex has been asked, or if it cannot be.
    static let codexFallback: [AIModelOption] = [
        AIModelOption(id: "gpt-6-luna", name: "GPT-6-Luna", efforts: allLevels),
        AIModelOption(id: "gpt-5.6-luna", name: "GPT-5.6-Luna", efforts: allLevels),
    ]

    /// The last listing from each provider, for names and effort levels.
    @MainActor private static var cache: [AIProvider: [AIModelOption]] = [:]

    @MainActor static func known(_ provider: AIProvider) -> [AIModelOption] {
        if let listed = cache[provider] { return listed }
        return switch provider {
        case .claudeCode: claude
        case .codex: codexFallback
        case .antigravity, .ollama: []
        }
    }

    /// Asks the provider for its models. Nil when it cannot be asked.
    @MainActor static func load(_ settings: AISettings) async -> [AIModelOption]? {
        let provider = settings.provider
        let listed: [AIModelOption]?
        switch provider {
        case .claudeCode:
            listed = claude
        case .codex:
            listed = await list(provider, settings.cliPath, ["debug", "models"]).map(codexModels)
        case .antigravity:
            listed = await list(provider, settings.cliPath, ["models"]).map(antigravityModels)
        case .ollama:
            listed = await ollamaModels(baseURL: settings.customBaseURL)
        }
        guard let listed, !listed.isEmpty else { return nil }
        cache[provider] = listed
        return listed
    }

    private static func list(_ provider: AIProvider, _ path: String, _ arguments: [String]) async -> String? {
        guard let executable = await Task.detached(operation: {
            CLIDiscovery.locate(provider, customPath: path)
        }).value else { return nil }
        return await AIProcess.output(of: executable, arguments)
    }

    /// The effort levels `model` accepts. A blank model is the CLI's own default.
    static func efforts(provider: AIProvider, model: String, options: [AIModelOption]) -> [String] {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if let option = options.first(where: { $0.id == model }) { return option.efforts }
        switch provider {
        case .claudeCode:
            // Aliases and unlisted IDs: Claude Code lowers a level the model does not have.
            return model.contains("haiku-4") ? [] : allLevels
        case .codex:
            // The default model is not named, so offer what every listed one accepts.
            guard model.isEmpty, let first = options.first else { return [] }
            return options.dropFirst().reduce(first.efforts) { shared, option in
                shared.filter(option.efforts.contains)
            }
        case .antigravity, .ollama:
            return []
        }
    }

    /// The level to use when a model is picked. Antigravity names each level as a model of its
    /// own, so it must have one; the others may be left to their default.
    static func defaultEffort(provider: AIProvider, efforts: [String]) -> String {
        guard provider == .antigravity else { return "" }
        return efforts.contains("medium") ? "medium" : efforts.first ?? ""
    }

    static func title(effort: String) -> String {
        switch effort {
        case "": "Default"
        case "none": "Off"
        case "minimal": "Minimal"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra High"
        case "max": "Max"
        default: effort.capitalized
        }
    }

    // MARK: - Reading listings

    /// `codex debug models`
    static func codexModels(_ output: String) -> [AIModelOption] {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else { return [] }
        return models.compactMap { model in
            guard let id = model["slug"] as? String, model["visibility"] as? String == "list" else { return nil }
            let levels = model["supported_reasoning_levels"] as? [[String: Any]] ?? []
            return AIModelOption(id: id, name: model["display_name"] as? String ?? id,
                                 efforts: levels.compactMap { $0["effort"] as? String })
        }
    }

    /// `agy models`: lines of "id<tab>Name", with the effort as a suffix of the ID.
    static func antigravityModels(_ output: String) -> [AIModelOption] {
        var models: [AIModelOption] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 2, !fields[0].contains(" ") else { continue }
            var id = fields[0]
            var name = fields[1]
            var effort: String?
            if let level = allLevels.first(where: { id.hasSuffix("-" + $0) }) {
                id.removeLast(level.count + 1)
                if let bracket = name.range(of: " (", options: .backwards) { name = String(name[..<bracket.lowerBound]) }
                effort = level
            }
            if let index = models.firstIndex(where: { $0.id == id }) {
                if let effort { models[index].efforts.append(effort) }
            } else {
                models.append(AIModelOption(id: id, name: name, efforts: effort.map { [$0] } ?? []))
            }
        }
        for index in models.indices {
            models[index].efforts.sort { allLevels.firstIndex(of: $0)! < allLevels.firstIndex(of: $1)! }
        }
        return models
    }

    /// The levels in an Ollama `/api/show` reply. `thinking.values` holds names or on/off booleans.
    static func ollamaEfforts(_ show: [String: Any]) -> [String] {
        let values = (show["thinking"] as? [String: Any])?["values"] as? [Any] ?? []
        let names = values.compactMap { $0 as? String }
        // `CFBoolean` rather than `as? Bool`, which would also take numbers.
        let switches = values.compactMap { value -> Bool? in
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
        guard !names.isEmpty || switches.contains(true) else { return [] }
        let off = switches.contains(false) ? ["none"] : []
        return off + (names.isEmpty ? ["medium"] : names)
    }

    private static func ollamaModels(baseURL: String) async -> [AIModelOption]? {
        guard let names = await OllamaModelDiscovery.fetchModels(baseURL: baseURL) else { return nil }
        let address = OllamaModelDiscovery.tagsURL(for: baseURL).deletingLastPathComponent()
            .appendingPathComponent("show")
        var models: [AIModelOption] = []
        for name in names.prefix(60) {
            var request = URLRequest(url: address, timeoutInterval: 2.5)
            request.httpMethod = "POST"
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": name])
            let data = try? await URLSession.shared.data(for: request).0
            let show = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            models.append(AIModelOption(id: name, name: name, efforts: ollamaEfforts(show ?? [:])))
        }
        return models
    }
}
