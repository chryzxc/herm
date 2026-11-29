import Foundation

/// Hard limits on derived avatar data. Hits don't reorder the cache on every frame.
struct BotAvatarCache<Key: Hashable, Value> {
    private let countLimit: Int
    private let byteLimit: Int
    private var entries: [Key: (value: Value, cost: Int)] = [:]
    private var insertionOrder: [Key] = []
    private(set) var bytes = 0
    var count: Int { entries.count }

    init(countLimit: Int, byteLimit: Int) {
        self.countLimit = countLimit
        self.byteLimit = byteLimit
    }

    subscript(key: Key) -> Value? { entries[key]?.value }

    mutating func insert(_ value: Value, for key: Key, cost: Int) {
        guard countLimit > 0, cost >= 0, cost <= byteLimit else { return }
        if let previous = entries.removeValue(forKey: key) {
            insertionOrder.removeAll { $0 == key }
            bytes -= previous.cost
        }
        while count >= countLimit || bytes > byteLimit - cost {
            let oldest = insertionOrder.removeFirst()
            bytes -= entries.removeValue(forKey: oldest)?.cost ?? 0
        }
        entries[key] = (value, cost)
        insertionOrder.append(key)
        bytes += cost
    }
}
