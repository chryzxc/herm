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
            DockOptionPicker(
                label: "Saved text", selection: $templateID,
                options: [(value: nil, title: "No template")] + templates.map { (value: $0.id, title: $0.name) },
                maxTitleWidth: 260)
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

    private func title(_ run: PromptRun) -> String { "\(run.time) · \(String(run.output.prefix(42)))" }

    private func slot(_ name: String, model: Binding<String>, selection: Binding<UUID?>, excluding: UUID?) -> some View
    {
        let choices = PromptRun.matches(runs, input: exact ? preview : nil, model: model.wrappedValue)
        return VStack(alignment: .leading, spacing: 8) {
            DockOptionPicker(
                label: "Model \(name)", selection: model,
                options: [(value: "", title: "All recorded")]
                    + Set(runs.map(\.model)).sorted().map { (value: $0, title: $0) },
                maxTitleWidth: 140
            ).onChange(of: model.wrappedValue) { selection.wrappedValue = nil }
            let none = choices.isEmpty ? "No matches" : "Select reply"
            let chosen = choices.first { $0.id == selection.wrappedValue }
            DockMenuPicker(
                "Run \(name)", title: chosen.map(title) ?? none, selection: selection, maxTitleWidth: 140
            ) {
                DockMenuOption(none, value: UUID?.none)
                ForEach(choices) { run in
                    DockMenuOption(title(run), value: Optional(run.id)).disabled(run.id == excluding)
                }
            }
            if let run = chosen {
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
