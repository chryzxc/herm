import SwiftUI

struct RepositoryHistoryVolume: View {
    let root: String
    let commit: RepositoryCommit
    @State private var expanded = false
    @State private var files: [ChangeVolume]?
    @State private var selected: String?
    @State private var patch: String?

    var body: some View {
        DisclosureGroup(commit.subject, isExpanded: $expanded) {
            if let files {
                if files.contains(where: { $0.weight > 0 }) {
                    ChangeTreemap(files: files, addition: .dockSuccess, deletion: .dockDestructive) { selected = $0 }
                        .frame(height: 220)
                }
                ForEach(files.filter { !$0.binary }) { file in
                    Button(file.id) { selected = file.id }.buttonStyle(.dockLink)
                }
                if files.contains(where: \.binary) {
                    Text("Binary changes").dockFont(.body, weight: .semibold)
                    ForEach(files.filter(\.binary)) { Text($0.id).textSelection(.enabled) }
                }
                if let selected {
                    Text(selected).dockFont(.body, weight: .semibold)
                    if let patch {
                        SharedDiffView(patch: patch, path: selected).id(selected)
                    } else {
                        Text("No text patch available")
                    }
                }
            } else {
                Text("File counts unavailable")
            }
        }
        .task(id: expanded) {
            guard expanded, files == nil,
                let detail = await RepositoryService.commitDetail(path: root, hash: commit.id),
                !Task.isCancelled
            else { return }
            files = detail.files.map {
                ChangeVolume(
                    id: $0.path, added: $0.additions ?? 0, removed: $0.deletions ?? 0,
                    binary: $0.additions == nil || $0.deletions == nil)
            }
        }
        .onChange(of: selected) { _, _ in patch = nil }
        .task(id: selected) {
            guard let selected, RepositoryService.isSafeRelativePath(selected), commit.id.allSatisfy(\.isHexDigit)
            else { return }
            let diff = await RepositoryService.runGit(
                path: root,
                arguments: [
                    "--literal-pathspecs", "show", "--format=", "--no-ext-diff", "--no-textconv", "--no-renames",
                    "--diff-merges=first-parent", commit.id, "--", selected,
                ], trimOutput: false)
            guard !Task.isCancelled, diff.exitCode == 0, !diff.output.isEmpty else { return }
            patch = RepositoryService.boundDiff(diff.output).text
        }
    }
}
