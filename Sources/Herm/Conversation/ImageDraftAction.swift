enum ImageDraftAction: String, CaseIterable {
    case explain = "Explain"
    case extract = "Extract text"
    case report = "Report a problem"

    var prompt: String {
        switch self {
        case .explain: "Explain what the attached image shows and what it means."
        case .extract: "Extract the visible text from the attached image. Mark anything unreadable."
        case .report:
            "Draft a problem report from the attached image.\nExpected: \nWhat happened: \nSteps to reproduce: "
        }
    }
}
