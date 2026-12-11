import Foundation

struct HermesLostTurn: Equatable {
    let admissionID: String
    let generation: Int
}

/// The canonical gateway publishes the same pending list on resume and in session.info.
struct HermesConversationQueue: Equatable {
    let lostTurn: HermesLostTurn?
    let queuedCount: Int

    init?(snapshot: [String: Any]) {
        guard let rows = snapshot["pending"] as? [[String: Any]] else { return nil }
        let blocked = rows.first { $0["status"] as? String == "unknown" }
        if let blocked {
            guard let admissionID = blocked["admission_id"] as? String, !admissionID.isEmpty,
                let generation = blocked["execution_generation"] as? Int, generation > 0
            else { return nil }
            lostTurn = HermesLostTurn(admissionID: admissionID, generation: generation)
        } else {
            lostTurn = nil
        }
        queuedCount = rows.count { $0["status"] as? String == "queued" }
    }
}
