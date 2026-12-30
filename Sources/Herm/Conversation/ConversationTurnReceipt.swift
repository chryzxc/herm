import SwiftUI

struct ConversationTurnReceipt: View {
    struct Fact: Identifiable {
        let id: String
        let value: String
    }

    var duration: String?
    var model: String?
    var tools: [String] = []
    var files: [String] = []
    var tests: String?
    var tokens: Int?

    var showsSummary: Bool { !files.isEmpty || tests != nil }

    var facts: [Fact] {
        let fields: [(String, String?)] = [
            ("Duration", duration), ("Model", model), ("Tools", tools.joined(separator: ", ")),
            ("Changed files", files.joined(separator: "\n")), ("Last test run", tests),
            ("Usage", tokens.map { "\($0) tokens" }),
        ]
        return fields.compactMap { label, value in
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Fact(id: label, value: value)
        }
    }

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
            ForEach(facts) { fact in
                GridRow {
                    Text(fact.id).foregroundStyle(Color.dockSecondaryText)
                    Text(verbatim: fact.value).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
