import Foundation

/// Classify live session decisions once. Unread completions and historical
/// failures have their own indicators and never imply an outstanding prompt.
enum SessionAttentionPolicy {
    static func foreground(_ status: HermesStatus?) -> SidebarSessionStatus? {
        switch status {
        case .needsApproval: .needsApproval
        case .needsClarification: .needsClarification
        default: nil
        }
    }

    static func reported(_ state: String) -> SidebarSessionStatus? {
        switch state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
        {
        case "needs_approval", "waiting_for_approval", "pending_approval": .needsApproval
        case "needs_clarification", "waiting_for_clarification", "pending_clarification": .needsClarification
        case "waiting", "waiting_for_input", "needs_input": .needsInput
        case "blocked": .blocked
        default: nil
        }
    }

    /// Hermes reports a bare `waiting` for any open request. The listing can confirm only an approval;
    /// a clarify or value prompt counts once Herm holds it (`DockModel.sidebarPrompts`), the same
    /// prompt the notch and chat answer, so an answered request never lingers in Needs you.
    /// An unknown approval (failed read) keeps the generic wait rather than inventing a clear state.
    static func waiting(pendingApproval: Bool?) -> SidebarSessionStatus? {
        switch pendingApproval {
        case true?: .needsApproval
        case false?: nil
        case nil: .needsInput
        }
    }

    static func priority(_ status: SidebarSessionStatus) -> Int {
        switch status {
        case .needsApproval: 4
        case .needsClarification: 3
        case .blocked: 2
        case .needsInput: 1
        case .none, .working, .failed, .unreadComplete: 0
        }
    }

    static func preferred(_ lhs: SidebarSessionStatus, _ rhs: SidebarSessionStatus) -> SidebarSessionStatus {
        priority(lhs) >= priority(rhs) ? lhs : rhs
    }
}

extension HermesStatus {
    var attentionStatus: SidebarSessionStatus? { SessionAttentionPolicy.foreground(self) }
}

extension DockModel.SessionAttention {
    var ownerProfileID: String? { responseTarget?.profileID ?? profileID }

    /// Only approval and clarify have a supported inline response mechanism.
    var noticeKind: HermNotice.Kind? {
        switch status {
        case .needsApproval: .approval
        case .needsClarification: .clarification
        default: nil
        }
    }

    func matches(_ session: HermesSession) -> Bool {
        guard let profile = ownerProfileID else { return true }
        return profile == (session.profileID ?? "default")
    }
}
