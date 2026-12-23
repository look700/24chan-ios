import SwiftUI

final class ReadStore {
    static let shared = ReadStore()

    private static let persistenceQueue = DispatchQueue(
        label: "app.reader2ch.read-progress-persistence",
        qos: .utility
    )
    // Доступ к persistedGeneration происходит только внутри persistenceQueue.
    private static var persistedGeneration: UInt64 = 0

    private var data: [String: Int] = [:]
    private var positions: [String: Int] = [:]
    private var saveTask: Task<Void, Never>?
    private var positionSaveTask: Task<Void, Never>?
    private var persistenceGeneration: UInt64 = 0
    private let storageKey = "readProgress"
    private let positionStorageKey = "threadScrollPositions"

    private init() { reload() }

    func reload() {
        if let d = UserDefaults.standard.data(forKey: storageKey),
           let v = try? JSONDecoder().decode([String: Int].self, from: d) {
            data = v
        } else {
            data = [:]
        }
        if let d = UserDefaults.standard.data(forKey: positionStorageKey),
           let v = try? JSONDecoder().decode([String: Int].self, from: d) {
            positions = v
        } else {
            positions = [:]
        }
    }

    private func key(_ board: String, _ num: Int) -> String { "\(board)/\(num)" }

    /// Value snapshot used by the saved-thread library; callers cannot mutate persisted progress.
    func libraryProgressSnapshot() -> (lastRead: [String: Int], scrollPositions: [String: Int]) {
        (data, positions)
    }

    func lastRead(board: String, num: Int) -> Int? {
        guard !PrivacyMode.isEnabled else { return nil }
        return data[key(board, num)]
    }

    func isVisited(board: String, num: Int) -> Bool {
        guard !PrivacyMode.isEnabled else { return false }
        return data[key(board, num)] != nil
    }

    /// Номер поста, на котором пользователь остановился, включая прокрутку назад.
    func scrollPosition(board: String, num: Int) -> Int? {
        guard !PrivacyMode.isEnabled else { return nil }
        return positions[key(board, num)]
    }

    func setScrollPosition(board: String, num: Int, post: Int) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "paranoia"),
              !defaults.bool(forKey: "disableHistory"),
              positions[key(board, num)] != post else { return }
        positions[key(board, num)] = post
        positionSaveTask?.cancel()
        positionSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.enqueuePersistence()
            self.positionSaveTask = nil
        }
    }

    func visit(board: String, num: Int) {
        if UserDefaults.standard.bool(forKey: "paranoia") { return }
        let k = key(board, num)
        if data[k] == nil {
            data[k] = 0
            schedule()
        }
    }

    func setLastRead(board: String, num: Int, post: Int) {
        if UserDefaults.standard.bool(forKey: "paranoia") { return }
        let k = key(board, num)
        if post > (data[k] ?? 0) {
            data[k] = post
            schedule()
        }
    }

    func clear() {
        data = [:]
        positions = [:]
        saveTask?.cancel()
        saveTask = nil
        positionSaveTask?.cancel()
        positionSaveTask = nil

        persistenceGeneration &+= 1
        let generation = persistenceGeneration
        Self.persistenceQueue.sync {
            guard generation >= Self.persistedGeneration else { return }
            if let encoded = try? JSONEncoder().encode([String: Int]()) {
                UserDefaults.standard.set(encoded, forKey: storageKey)
            }
            UserDefaults.standard.removeObject(forKey: positionStorageKey)
            Self.persistedGeneration = generation
        }
    }

    /// Немедленно ставит актуальный снимок в очередь, не задерживая переход между экранами.
    func flush() {
        cancelPendingSaves()
        enqueuePersistence()
    }

    /// Обязательный сброс для резервной копии и ухода приложения в фон.
    func flushAndWait() {
        cancelPendingSaves()
        persistenceGeneration &+= 1
        let generation = persistenceGeneration
        let dataSnapshot = data
        let positionsSnapshot = positions
        let shouldPersist = !UserDefaults.standard.bool(forKey: "paranoia")

        Self.persistenceQueue.sync {
            Self.writeSnapshot(
                data: dataSnapshot,
                positions: positionsSnapshot,
                generation: generation,
                shouldPersist: shouldPersist,
                storageKey: storageKey,
                positionStorageKey: positionStorageKey
            )
        }
    }

    private func cancelPendingSaves() {
        saveTask?.cancel()
        saveTask = nil
        positionSaveTask?.cancel()
        positionSaveTask = nil
    }

    private func schedule() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 800_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.enqueuePersistence()
            self.saveTask = nil
        }
    }

    /// Снимок словарей создаётся на вызывающем потоке; сериализация и запись — в фоне.
    private func enqueuePersistence() {
        persistenceGeneration &+= 1
        let generation = persistenceGeneration
        let dataSnapshot = data
        let positionsSnapshot = positions
        let shouldPersist = !UserDefaults.standard.bool(forKey: "paranoia")

        Self.persistenceQueue.async {
            Self.writeSnapshot(
                data: dataSnapshot,
                positions: positionsSnapshot,
                generation: generation,
                shouldPersist: shouldPersist,
                storageKey: self.storageKey,
                positionStorageKey: self.positionStorageKey
            )
        }
    }

    private static func writeSnapshot(
        data: [String: Int],
        positions: [String: Int],
        generation: UInt64,
        shouldPersist: Bool,
        storageKey: String,
        positionStorageKey: String
    ) {
        // Отложенный старый debounce не должен перезаписать более новый flush.
        guard generation >= persistedGeneration else { return }
        guard shouldPersist else {
            persistedGeneration = generation
            return
        }
        if let encoded = try? JSONEncoder().encode(data) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
        if let encoded = try? JSONEncoder().encode(positions) {
            UserDefaults.standard.set(encoded, forKey: positionStorageKey)
        }
        persistedGeneration = generation
    }
}
