import CircuitEngine
import Foundation

/// One saved conversation. Chats belong to the app, not to a circuit file: documents stay free of
/// them, and each chat only notes which circuit it was about.
struct AIChat: Codable, Identifiable, Sendable {
    var id = UUID()
    var title = ""
    var documentTitle = ""
    var updated = Date()
    var messages: [AIMessage] = []
    var attachments: [AIAttachment] = []

    /// The first few words of the first message.
    static func title(for message: String) -> String {
        let words = message.split(whereSeparator: \.isWhitespace)
        let title = words.prefix(5).joined(separator: " ")
        let short = title.count > 60 ? String(title.prefix(60)) : title
        return words.count > 5 || title.count > 60 ? short + "…" : short
    }
}

/// The chats on disk, one file each, newest first.
@MainActor
final class AIChatStore {
    static let didChange = Notification.Name("BreadboardStudio.ai.chatsDidChange")
    static let shared = AIChatStore(folder: URL.applicationSupportDirectory
        .appendingPathComponent("Breadboard Studio/AI Chats", isDirectory: true))

    let folder: URL
    private(set) var chats: [AIChat] = []

    init(folder: URL) {
        self.folder = folder
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        // A file that cannot be read is skipped and left where it is.
        chats = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(AIChat.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updated > $1.updated }
    }

    func chat(_ id: UUID) -> AIChat? { chats.first { $0.id == id } }

    /// Keeps `chat`, or forgets it if nothing has been said.
    ///
    /// Another window may hold an older copy of the same chat, so what is already stored is merged
    /// in rather than replaced. Returns the merged chat. Use the `remove` methods to take
    /// something out.
    @discardableResult
    func save(_ incoming: AIChat) -> AIChat {
        var chat = incoming
        if let stored = self.chat(incoming.id) {
            chat.messages = Self.merged(stored.messages, incoming.messages)
            chat.attachments = Self.merged(stored.attachments, incoming.attachments)
            if chat.title.isEmpty { chat.title = stored.title }
        }
        guard !chat.messages.isEmpty else { return chat }
        write(chat)
        return chat
    }

    /// Takes messages out of a chat, forgetting the chat once nothing is left in it.
    func remove(messages: Set<UUID>, from id: UUID) {
        guard var chat = chat(id) else { return }
        chat.messages.removeAll { messages.contains($0.id) }
        if chat.messages.isEmpty { delete(id) } else { write(chat) }
    }

    func remove(attachment: UUID, from id: UUID) {
        guard var chat = chat(id) else { return }
        chat.attachments.removeAll { $0.id == attachment }
        write(chat)
    }

    /// `base` with `changes` laid over it: items are matched by ID, and new ones go after the
    /// item they followed.
    private static func merged<Item: Identifiable>(_ base: [Item], _ changes: [Item]) -> [Item] {
        var result = base
        var previous: Item.ID?
        for item in changes {
            if let index = result.firstIndex(where: { $0.id == item.id }) {
                result[index] = item
            } else if let previous, let index = result.firstIndex(where: { $0.id == previous }) {
                result.insert(item, at: index + 1)
            } else {
                result.append(item)
            }
            previous = item.id
        }
        return result
    }

    private func write(_ chat: AIChat) {
        chats.removeAll { $0.id == chat.id }
        let index = chats.firstIndex { $0.updated < chat.updated } ?? chats.endIndex
        chats.insert(chat, at: index)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var stored = chat
        stored.attachments = chat.attachments.map(Self.stored)
        try? JSONEncoder().encode(stored).write(to: url(chat.id), options: .atomic)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func delete(_ id: UUID) {
        chats.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: url(id))
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// The text and pictures sent to the model are always kept; a large original is not.
    private static func stored(_ attachment: AIAttachment) -> AIAttachment {
        guard let data = attachment.data, data.count > 5_000_000 else { return attachment }
        var copy = AIAttachment(filename: attachment.filename, byteCount: attachment.byteCount, content: attachment.content)
        copy.id = attachment.id
        return copy
    }

    private func url(_ id: UUID) -> URL {
        folder.appendingPathComponent("\(id.uuidString).json")
    }
}
