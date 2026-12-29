enum MessageDeliveryStatus: Equatable {
    case sending, accepted, queued, waitingForApproval, unconfirmed

    func presented(approvalPending: Bool) -> Self {
        self == .queued && approvalPending ? .waitingForApproval : self
    }

    var label: String {
        switch self {
        case .sending: "Waiting for gateway"
        case .accepted: "Accepted"
        case .queued: "Queued"
        case .waitingForApproval: "Waiting for approval"
        case .unconfirmed: "Delivery unconfirmed"
        }
    }
}
