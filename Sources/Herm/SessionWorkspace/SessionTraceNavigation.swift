import Foundation

enum SessionTraceNavigation {
    static func nextFailure(in rows: [SessionTraceRow], after selectedID: String?) -> String? {
        let failures = rows.filter { $0.kind != .turn && $0.failed }
        guard !failures.isEmpty else { return nil }
        guard let index = failures.firstIndex(where: { $0.id == selectedID }) else { return failures[0].id }
        return failures[(index + 1) % failures.count].id
    }
}

struct SessionTraceFocus: Equatable {
    let workerID: String
    let rowID: String
    let id = UUID()

    func target(in rows: [SessionTraceRow]) -> String? {
        let worker = "agent:" + workerID
        guard rows.contains(where: { $0.id == worker && $0.kind == .agent }) else { return nil }
        if rows.contains(where: { $0.id == rowID && ($0.id == worker || $0.parentID == worker) }) { return rowID }
        return worker
    }
}
