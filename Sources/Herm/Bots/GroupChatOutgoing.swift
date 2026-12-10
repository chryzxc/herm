import CryptoKit
import Foundation

enum GroupOutgoingDelivery: Equatable {
    case pending
    case confirmed
    case failed

    var label: String? {
        switch self {
        case .pending: "Pending"
        case .confirmed: nil
        case .failed: "Send failed"
        }
    }
}

struct GroupOutgoingMessage {
    let event: GroupRoomEvent
    let previewDate: Date
    var delivery: GroupOutgoingDelivery = .pending
    var supersededInPreview = false

    @MainActor func matches(_ candidate: GroupRoomEvent) -> Bool {
        let digest = SHA256.hash(data: Data(event.id.utf8)).map { String(format: "%02x", $0) }.joined()
        return candidate.kind == .user
            && (candidate.id == event.id || candidate.id == "user:" + digest)
            && (candidate.threadID ?? GroupChatStore.mainThreadID) == (event.threadID ?? GroupChatStore.mainThreadID)
    }

    @MainActor func accepts(_ receipt: [String: Any]) -> Bool {
        guard receipt["accepted"] as? Bool == true,
            receipt["client_event_id"] as? String == event.id,
            let raw = receipt["event"] as? [String: Any], let accepted = GroupRoomEvent(raw)
        else { return false }
        return matches(accepted)
    }

    var preview: GroupLastMessage {
        let text = event.text.isEmpty ? (event.attachments.first?.name ?? "") : event.text
        let line = text.drop(while: \.isNewline).prefix(240).prefix { !$0.isNewline }
        return GroupLastMessage(text: "You: \(line)", date: previewDate, delivery: delivery)
    }
}
