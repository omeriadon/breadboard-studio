import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

// MARK: - Provider & settings

public enum AIProvider: String, CaseIterable, Codable, Sendable {
    case anthropic
    case openAI
    case gemini
    /// Ollama, or any server that speaks the OpenAI Chat Completions API.
    case ollama

    public var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI:    "OpenAI"
        case .gemini:    "Google Gemini"
        case .ollama:    "Local / OpenAI-Compatible"
        }
    }

    public var modelPresets: [String] {
        switch self {
        case .anthropic: ["claude-sonnet-5-6", "claude-opus-5-6", "claude-haiku-5-5"]
        case .openAI:    ["gpt-6.3-astra", "gpt-6.2-sol"]
        case .gemini:    ["gemini-3.8-flash", "gemini-4-argon"]
        case .ollama:    ["llama3.2", "qwen3", "gemma3"]
        }
    }

    public var defaultModel: String { modelPresets[0] }

    public var requiresAPIKey: Bool { self != .ollama }
}

/// Persisted in `UserDefaults`. Keys and models are kept per provider, so switching
/// provider never sends one service's API key to another.
public struct AISettings: Codable, Equatable, Sendable {
    public static let defaultBaseURL = "http://localhost:11434/v1"
    public static let didChange = Notification.Name("BreadboardStudio.ai.settingsDidChange")

    private static let prefix = "BreadboardStudio.ai."

    public var provider: AIProvider
    public var model: String
    public var apiKey: String
    public var customBaseURL: String
    public var includeCircuitContext: Bool

    public init(
        provider: AIProvider = .anthropic,
        model: String? = nil,
        apiKey: String = "",
        customBaseURL: String = AISettings.defaultBaseURL,
        includeCircuitContext: Bool = true
    ) {
        self.provider = provider
        self.model = model ?? provider.defaultModel
        self.apiKey = apiKey
        self.customBaseURL = customBaseURL
        self.includeCircuitContext = includeCircuitContext
    }

    /// Whether there is enough here to send a request.
    public var isConfigured: Bool {
        !provider.requiresAPIKey || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Loads the stored settings, for `provider` if given or else the selected one.
    public static func load(provider: AIProvider? = nil, from defaults: UserDefaults = .standard) -> AISettings {
        let selected = provider
            ?? defaults.string(forKey: prefix + "provider").flatMap(AIProvider.init(rawValue:))
            ?? .anthropic
        let model = defaults.string(forKey: prefix + "model." + selected.rawValue)
        return AISettings(
            provider: selected,
            model: model?.isEmpty == false ? model : nil,
            apiKey: defaults.string(forKey: prefix + "apiKey." + selected.rawValue) ?? "",
            customBaseURL: defaults.string(forKey: prefix + "baseURL") ?? defaultBaseURL,
            includeCircuitContext: defaults.object(forKey: prefix + "includeCircuitContext") as? Bool ?? true
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(provider.rawValue, forKey: Self.prefix + "provider")
        defaults.set(model, forKey: Self.prefix + "model." + provider.rawValue)
        defaults.set(apiKey, forKey: Self.prefix + "apiKey." + provider.rawValue)
        defaults.set(customBaseURL, forKey: Self.prefix + "baseURL")
        defaults.set(includeCircuitContext, forKey: Self.prefix + "includeCircuitContext")
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

// MARK: - Messages & attachments

public struct AIMessage: Identifiable, Sendable {
    public enum Role: String, Sendable {
        case user
        case assistant
    }

    public let id = UUID()
    public let role: Role
    public let text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

/// A file added to the chat. Held in memory only; never written to a `.breadboard` document.
public struct AIAttachment: Identifiable, Sendable {
    public enum Content: Sendable {
        case image(data: Data, mediaType: String)
        case text(String)
        /// Anything that cannot be read as text; only its name and size are sent.
        case binary
    }

    public let id = UUID()
    public let filename: String
    public let byteCount: Int
    public let content: Content

    private static let maxFileBytes = 50_000_000
    private static let maxTextCharacters = 200_000
    private static let maxImageBytes = 3_500_000
    private static let maxImageSide: CGFloat = 2048

    public init(filename: String, byteCount: Int, content: Content) {
        self.filename = filename
        self.byteCount = byteCount
        self.content = content
    }

    /// Reads and converts a file. Does disk and image work, so call it off the main actor.
    public init(contentsOf url: URL) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .contentTypeKey])
        let size = values.fileSize ?? 0
        let type = values.contentType ?? UTType(filenameExtension: url.pathExtension)
        let name = url.lastPathComponent

        guard values.isDirectory != true, size <= Self.maxFileBytes else {
            self.init(filename: name, byteCount: size, content: .binary)
            return
        }
        let data = try Data(contentsOf: url)
        self.init(filename: name, byteCount: data.count, content: Self.content(of: data, type: type))
    }

    private static func content(of data: Data, type: UTType?) -> Content {
        if let type, type.conforms(to: .pdf), let document = PDFDocument(data: data) {
            let text = document.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .text(truncated(text.isEmpty ? "(This PDF has no extractable text. It may be a scan.)" : text))
        }
        // SVG is an image type, but the models read its source.
        if let type, type.conforms(to: .image), !type.conforms(to: .svg), let image = encodedImage(data, type: type) {
            return image
        }
        if !data.contains(0), let text = String(data: data, encoding: .utf8) {
            return .text(truncated(text))
        }
        return .binary
    }

    private static func truncated(_ text: String) -> String {
        guard text.count > maxTextCharacters else { return text }
        return String(text.prefix(maxTextCharacters)) + "\n[Truncated at \(maxTextCharacters) characters.]"
    }

    /// PNG, JPEG and WebP pass through when small enough; everything else (HEIC, TIFF, large
    /// photos) is redrawn as a JPEG that every provider accepts.
    private static func encodedImage(_ data: Data, type: UTType) -> Content? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        let width = properties[kCGImagePropertyPixelWidth] as? CGFloat ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? CGFloat ?? 0

        let passThrough: [UTType] = [.png, .jpeg, .webP]
        if passThrough.contains(type), data.count <= maxImageBytes, max(width, height) <= maxImageSide,
           let mediaType = type.preferredMIMEType {
            return .image(data: data, mediaType: mediaType)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImageSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { return nil }
        return .image(data: jpeg, mediaType: "image/jpeg")
    }

    /// The text block that stands for this file in a request.
    fileprivate var promptText: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
        return switch content {
        case .image:          "Attached image: \(filename)"
        case .text(let text): "Attached file: \(filename) (\(size))\n<file>\n\(text)\n</file>"
        case .binary:         "Attached file: \(filename) (\(size)). Its contents could not be read as text."
        }
    }
}

// MARK: - Client

public enum AIChatError: LocalizedError {
    case missingAPIKey(AIProvider)
    case invalidBaseURL(String)
    case server(status: Int, message: String)
    case refused(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider): "Add your \(provider.displayName) API key in AI Settings."
        case .invalidBaseURL(let url):     "“\(url)” is not a valid base URL."
        case .server(let status, let message): "Request failed (\(status)): \(message)"
        case .refused(let reason):         "The model declined to answer (\(reason))."
        case .emptyResponse:               "The model returned an empty response."
        }
    }
}

public final class AIChatClient: Sendable {
    private static let maxOutputTokens = 16_000
    private static let systemPrompt = """
    You are the electronics assistant inside Breadboard Studio, a Mac app for designing and \
    simulating breadboard circuits. Help with circuit design, debugging, component choice and \
    theory. You cannot edit the circuit yourself, so describe changes as steps. Reply in plain, \
    concise text.
    """

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Sends the conversation and returns the reply. Attachments go with the latest user message.
    public func send(
        messages: [AIMessage],
        attachments: [AIAttachment],
        circuitContext: String?,
        settings: AISettings
    ) async throws -> String {
        let key = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.provider.requiresAPIKey, key.isEmpty {
            throw AIChatError.missingAPIKey(settings.provider)
        }
        var system = Self.systemPrompt
        if settings.includeCircuitContext, let circuitContext, !circuitContext.isEmpty {
            system += "\n\nThe circuit currently open:\n<circuit>\n\(circuitContext)\n</circuit>"
        }
        let lastUser = messages.last { $0.role == .user }?.id
        let turns = messages.map { (message: $0, files: $0.id == lastUser ? attachments : []) }

        switch settings.provider {
        case .anthropic: return try await sendAnthropic(turns, system: system, key: key, model: settings.model)
        case .gemini:    return try await sendGemini(turns, system: system, key: key, model: settings.model)
        case .openAI:
            return try await sendOpenAI(turns, system: system, key: key, model: settings.model,
                                        base: "https://api.openai.com/v1")
        case .ollama:
            return try await sendOpenAI(turns, system: system, key: key, model: settings.model,
                                        base: settings.customBaseURL)
        }
    }

    private typealias Turn = (message: AIMessage, files: [AIAttachment])

    // MARK: Anthropic Messages

    private func sendAnthropic(_ turns: [Turn], system: String, key: String, model: String) async throws -> String {
        let messages: [[String: Any]] = turns.map { turn in
            var content: [[String: Any]] = []
            for file in turn.files {
                content.append(["type": "text", "text": file.promptText])
                if case .image(let data, let mediaType) = file.content {
                    content.append([
                        "type": "image",
                        "source": ["type": "base64", "media_type": mediaType, "data": data.base64EncodedString()],
                    ])
                }
            }
            content.append(["type": "text", "text": turn.message.text])
            return ["role": turn.message.role.rawValue, "content": content]
        }
        let reply = try await post(
            "https://api.anthropic.com/v1/messages",
            headers: ["x-api-key": key, "anthropic-version": "2023-06-01"],
            body: ["model": model, "max_tokens": Self.maxOutputTokens, "system": system, "messages": messages]
        )
        let stop = reply["stop_reason"] as? String
        if stop == "refusal" { throw AIChatError.refused("refusal") }
        let blocks = reply["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        return try Self.finished(text, truncated: stop == "max_tokens")
    }

    // MARK: OpenAI Chat Completions

    private func sendOpenAI(
        _ turns: [Turn], system: String, key: String, model: String, base: String
    ) async throws -> String {
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        for turn in turns {
            // Plain string content is what the widest range of compatible servers accept.
            guard !turn.files.isEmpty else {
                messages.append(["role": turn.message.role.rawValue, "content": turn.message.text])
                continue
            }
            var content: [[String: Any]] = []
            for file in turn.files {
                content.append(["type": "text", "text": file.promptText])
                if case .image(let data, let mediaType) = file.content {
                    content.append([
                        "type": "image_url",
                        "image_url": ["url": "data:\(mediaType);base64,\(data.base64EncodedString())"],
                    ])
                }
            }
            content.append(["type": "text", "text": turn.message.text])
            messages.append(["role": turn.message.role.rawValue, "content": content])
        }
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        let reply = try await post(
            trimmed + "/chat/completions",
            headers: key.isEmpty ? [:] : ["Authorization": "Bearer \(key)"],
            body: ["model": model, "messages": messages]
        )
        let choice = (reply["choices"] as? [[String: Any]])?.first
        let message = choice?["message"] as? [String: Any]
        if let refusal = message?["refusal"] as? String { throw AIChatError.refused(refusal) }
        return try Self.finished(message?["content"] as? String ?? "",
                                 truncated: choice?["finish_reason"] as? String == "length")
    }

    // MARK: Gemini generateContent

    private func sendGemini(_ turns: [Turn], system: String, key: String, model: String) async throws -> String {
        let contents: [[String: Any]] = turns.map { turn in
            var parts: [[String: Any]] = []
            for file in turn.files {
                parts.append(["text": file.promptText])
                if case .image(let data, let mediaType) = file.content {
                    parts.append(["inlineData": ["mimeType": mediaType, "data": data.base64EncodedString()]])
                }
            }
            parts.append(["text": turn.message.text])
            return ["role": turn.message.role == .user ? "user" : "model", "parts": parts]
        }
        let name = model.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._"))) ?? model
        let reply = try await post(
            "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent",
            headers: ["x-goog-api-key": key],
            body: ["systemInstruction": ["parts": [["text": system]]], "contents": contents]
        )
        if let reason = (reply["promptFeedback"] as? [String: Any])?["blockReason"] as? String {
            throw AIChatError.refused(reason)
        }
        let candidate = (reply["candidates"] as? [[String: Any]])?.first
        let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        let finish = candidate?["finishReason"] as? String
        if text.isEmpty, let finish, finish != "STOP" { throw AIChatError.refused(finish) }
        return try Self.finished(text, truncated: finish == "MAX_TOKENS")
    }

    // MARK: Transport

    private static func finished(_ text: String, truncated: Bool) throws -> String {
        guard !text.isEmpty else { throw AIChatError.emptyResponse }
        return truncated ? text + "\n\n[Reply cut off at the length limit.]" : text
    }

    private func post(_ address: String, headers: [String: String], body: [String: Any]) async throws -> [String: Any] {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
            throw AIChatError.invalidBaseURL(address)
        }
        var request = URLRequest(url: url, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let error = json?["error"]
            let message = (error as? [String: Any])?["message"] as? String
                ?? error as? String
                ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw AIChatError.server(status: status, message: message)
        }
        guard let json else { throw AIChatError.emptyResponse }
        return json
    }
}
