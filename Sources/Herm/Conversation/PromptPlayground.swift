import SwiftUI

struct PromptRun: Identifiable {
    let id: UUID
    let model: String
    let input: String
    let output: String
    var time = ""

    static func matches(_ runs: [Self], input: String?, model: String) -> [Self] {
        runs.filter { (input == nil || $0.input == input) && (model.isEmpty || $0.model == model) }
    }
}

struct PromptTemplateText: Identifiable {
    let id: UUID
    let name: String
    let text: String

    func preview(context: String) -> String {
        if text.contains("{{context}}") { return text.replacingOccurrences(of: "{{context}}", with: context) }
        return context.isEmpty ? text : text + "\n\n" + context
    }
}

struct PromptPlayground: View {
    let templates: [PromptTemplateText]
    let runs: [PromptRun]
    @State private var templateID: UUID?
    @State private var context = ""
    @State private var exact = true
    @State private var left: UUID?
    @State private var right: UUID?
    @State private var leftModel = ""
    @State private var rightModel = ""

    private var preview: String? {
        templates.first { $0.id == templateID }?.preview(context: context)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Saved text", selection: $templateID) {
                Text("No template").tag(nil as UUID?)
                ForEach(templates) { Text($0.name).tag(Optional($0.id)) }
            }
            if let preview {
                TextField("Context replaces {{context}} or follows the template", text: $context, axis: .vertical)
                    .lineLimit(2...4)
                Text(preview).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Toggle("Match this exact input text", isOn: $exact)
            }
            Divider()
            if runs.isEmpty {
                Text("No text replies paired with a request in this chat.").foregroundStyle(Color.dockSecondaryText)
            } else {
                Text("Compare recorded replies").fontWeight(.semibold)
                HStack(alignment: .top, spacing: 12) {
                    slot("A", model: $leftModel, selection: $left, excluding: right)
                    Divider()
                    slot("B", model: $rightModel, selection: $right, excluding: left)
                }
            }
        }
        .onChange(of: exact ? preview : nil) {
            left = nil
            right = nil
        }
    }

    private func slot(_ name: String, model: Binding<String>, selection: Binding<UUID?>, excluding: UUID?) -> some View
    {
        let choices = PromptRun.matches(runs, input: exact ? preview : nil, model: model.wrappedValue)
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Model \(name)", selection: model) {
                Text("All recorded").tag("")
                ForEach(Set(runs.map(\.model)).sorted(), id: \.self) { Text($0).tag($0) }
            }.onChange(of: model.wrappedValue) { selection.wrappedValue = nil }
            Picker("Run \(name)", selection: selection) {
                Text(choices.isEmpty ? "No matches" : "Select reply").tag(nil as UUID?)
                ForEach(choices) { run in
                    Text("\(run.time) · \(String(run.output.prefix(42)))").tag(Optional(run.id))
                        .disabled(run.id == excluding)
                }
            }
            if let run = choices.first(where: { $0.id == selection.wrappedValue }) {
                PromptOutput(run: run)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PromptOutput: View {
    let run: PromptRun

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(run.model).fontWeight(.semibold)
            Text(run.input).foregroundStyle(Color.dockSecondaryText)
            Divider()
            Text(run.output)
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
}
