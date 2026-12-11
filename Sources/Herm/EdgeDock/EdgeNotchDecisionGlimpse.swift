import Foundation

enum EdgeNotchDecisionGlimpse: Equatable {
    case request(AttentionRequest, gatewayID: String?, instanceID: UUID?)
    case delivery(EdgeDeliveryQuestion)

    func select(from tasks: [EdgeNotchTask]) -> [EdgeNotchTask] {
        guard
            let task = tasks.first(where: { task in
                guard task.isStatusCurrent else { return false }
                switch self {
                case .request(let request, let gatewayID, let instanceID):
                    return task.attentionRequest == request && task.gatewayID == gatewayID
                        && task.gatewayInstanceID == instanceID
                case .delivery(let question):
                    return task.deliveryQuestion == question
                }
            })
        else { return [] }
        return [task]
    }
}
