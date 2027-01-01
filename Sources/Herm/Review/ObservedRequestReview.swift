import SwiftUI

struct ObservedRequestReview: View {
    var closeAction: (() -> Void)?
    let comparison: ObservedRequestComparison
    @State private var selected: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        DockExpandedPage(
            title: "This turn", subtitle: "Verified local interval · includes manual edits · line authorship unknown",
            close: { if let closeAction { closeAction() } else { dismiss() } }
        ) {
            DockWorkspaceSplit(
                leading: DockSelectionList(items: comparison.patches.map(\.path), selection: $selected) { path in
                    Text(path).dockFont(.body).lineLimit(1).truncationMode(.middle).help(path)
                },
                trailing: Group {
                    if let patch = comparison.patches.first(where: { $0.path == selected }) {
                        ScrollView {
                            SharedDiffView(
                                patch: patch.text, path: patch.path, projectPath: comparison.path,
                                owningSession: comparison.origin.session
                            ).dockPadding(12)
                        }
                    } else {
                        Text("Choose a changed file.").dockFont(.body).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                },
                initialLeadingWidth: 280, minimumLeadingWidth: 220, maximumLeadingWidth: 360,
                minimumTrailingWidth: 400)
        }.background(Color.dockCanvas).frame(minWidth: 800, idealWidth: 1100, minHeight: 560, idealHeight: 740)
            .onAppear { selected = comparison.patches.first?.path }
    }
}
