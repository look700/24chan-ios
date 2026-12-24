import Foundation

struct FourChanComposeDraft: Codable, Equatable {
    var text: String
    var name: String
    var subject: String

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum FourChanDraftStore {
    private static let keyPrefix = "fourChanDraft.v1."

    private static func key(board: String, thread: Int) -> String {
        "\(keyPrefix)\(board).\(thread)"
    }

    static func load(board: String, thread: Int) -> FourChanComposeDraft? {
        guard !UserDefaults.standard.bool(forKey: "paranoia"),
              let data = UserDefaults.standard.data(forKey: key(board: board, thread: thread)) else {
            return nil
        }
        return try? JSONDecoder().decode(FourChanComposeDraft.self, from: data)
    }

    static func save(_ draft: FourChanComposeDraft, board: String, thread: Int) {
        let defaults = UserDefaults.standard
        let storageKey = key(board: board, thread: thread)
        guard !defaults.bool(forKey: "paranoia"), !draft.isEmpty,
              let data = try? JSONEncoder().encode(draft) else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        defaults.set(data, forKey: storageKey)
    }

    static func clear(board: String, thread: Int) {
        UserDefaults.standard.removeObject(forKey: key(board: board, thread: thread))
    }

    static func clearAll() {
        let defaults = UserDefaults.standard
        for storedKey in Array(defaults.dictionaryRepresentation().keys) where storedKey.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: storedKey)
        }
    }
}

/// Имя, введённое на конкретной доске, запоминается отдельно от общего значения по умолчанию.
enum FourChanBoardNameStore {
    private static let keyPrefix = "fourChanBoardName.v1."

    static func load(board: String) -> String? {
        guard !UserDefaults.standard.bool(forKey: "paranoia") else { return nil }
        let value = UserDefaults.standard.string(forKey: keyPrefix + board)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    static func save(_ name: String, board: String) {
        let defaults = UserDefaults.standard
        let storageKey = keyPrefix + board
        guard !defaults.bool(forKey: "paranoia") else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.lowercased() != "anonymous" else {
            defaults.removeObject(forKey: storageKey)
            return
        }
        defaults.set(value, forKey: storageKey)
    }

    static func clearAll() {
        let defaults = UserDefaults.standard
        for storedKey in Array(defaults.dictionaryRepresentation().keys)
            where storedKey.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: storedKey)
        }
    }
}
