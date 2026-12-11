/// Preserves arrival order across live updates. Only a reset or restored snapshot rebuilds the index.
struct ConversationToolCallLog {
    private(set) var calls: [ActiveToolCall]
    private var indices: [String: Int] = [:]

    init(_ calls: [ActiveToolCall] = []) {
        self.calls = calls
        for (index, call) in calls.enumerated() where indices[call.id] == nil {
            indices[call.id] = index
        }
    }

    func index(for id: String) -> Int? { indices[id] }

    @discardableResult
    mutating func upsert(_ call: ActiveToolCall) -> Bool {
        if let index = indices[call.id] {
            guard calls[index] != call else { return false }
            calls[index] = call
        } else {
            indices[call.id] = calls.count
            calls.append(call)
        }
        return true
    }
}
