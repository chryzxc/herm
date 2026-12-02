import Foundation

actor RepositoryReadLimit {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) { available = count }

    func acquire() async {
        if available > 0 {
            available -= 1
        } else {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Shares only active reads. A fresh request follows, rather than joins, an older read.
actor RepositoryReadFlights<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let id: UUID
        let task: Task<Value, Never>
    }

    private var entries: [Key: Entry] = [:]

    func read(
        key: Key, fresh: Bool = false, onJoin: (@Sendable () -> Void)? = nil,
        load: @escaping @Sendable () async -> Value
    ) async -> Value {
        let previous = entries[key]
        if !fresh, let previous {
            onJoin?()
            return await previous.task.value
        }
        let id = UUID()
        let task = Task.detached {
            if let previous { _ = await previous.task.value }
            return await load()
        }
        entries[key] = Entry(id: id, task: task)
        let value = await task.value
        if entries[key]?.id == id { entries[key] = nil }
        return value
    }
}
