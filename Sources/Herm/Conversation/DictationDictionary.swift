import SwiftUI

struct DictationDictionary: View {
    let projectKey: String?
    @Environment(\.dismiss) private var dismiss
    @State private var personal = ""
    @State private var project = ""
    @State private var scoped = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Dictation dictionary").dockFont(.pageTitle)
            if projectKey != nil {
                DockSegmentedPicker(
                    selection: $scoped,
                    options: [(value: false, title: "Personal"), (value: true, title: "This project")]
                ).accessibilityLabel("Dictionary")
            }
            Text("One correction per line: git hub = GitHub").dockFont(.metadata).foregroundStyle(
                Color.dockSecondaryText)
            TextEditor(text: scoped ? $project : $personal).frame(height: 160).accessibilityLabel("Corrections")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.dockSecondary).keyboardShortcut(.cancelAction)
                Button("Save") {
                    UserDefaults.standard.set(personal, forKey: "herm.dictionary.personal")
                    if let projectKey { UserDefaults.standard.set(project, forKey: projectKey) }
                    dismiss()
                }.buttonStyle(.dockPrimary).keyboardShortcut(.defaultAction)
            }
        }.dockPadding(20).frame(width: 400).background(Color.dockCanvas)
            .onAppear {
                personal = UserDefaults.standard.string(forKey: "herm.dictionary.personal") ?? ""
                if let projectKey { project = UserDefaults.standard.string(forKey: projectKey) ?? "" }
            }
    }
}
