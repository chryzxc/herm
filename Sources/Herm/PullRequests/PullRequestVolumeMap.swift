import SwiftUI

struct PullRequestVolumeMap: View {
    let files: [PullRequestFile]
    let open: (String) -> Void

    var body: some View {
        let volumes = files.map { file in
            ChangeVolume(
                id: file.path, added: file.additions, removed: file.deletions,
                binary: file.patch?.hasPrefix("Binary files ") == true
                    || file.patch?.hasPrefix("GIT binary patch") == true)
        }
        if !files.isEmpty {
            DisclosureGroup("Change volume") {
                if volumes.contains(where: { !$0.binary && $0.weight > 0 }) {
                    ChangeTreemap(files: volumes, addition: .dockSuccess, deletion: .dockDestructive, open: open)
                        .frame(height: 210)
                }
                ForEach(volumes.filter(\.binary)) { file in
                    Button("Binary · \(file.id)") { open(file.id) }.buttonStyle(.dockLink)
                }
                if files.contains(where: { $0.patch == nil }) {
                    Text("Missing patches have unknown file type. Zero-volume files appear only in the list.")
                        .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                }
            }.dockFont(.body).dockPadding(8)
        }
    }
}
