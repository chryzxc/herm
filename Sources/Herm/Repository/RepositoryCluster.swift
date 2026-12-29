import SwiftUI

struct RepositoryCluster: View {
    enum Lens: String, CaseIterable {
        case dependencies = "Dependencies"
        case changes = "Changes"
        case activity = "Activity"
        case history = "History"
        case impact = "Impact"
        case tests = "Tests"
    }
    let model: DockModel
    let root: String
    let showsActivity: Bool
    @State private var lens = Lens.dependencies
    @State private var paths: [String] = []
    @State private var indices: [String: RepositorySourceIndex] = [:]
    @State private var focus: String?
    @State private var changes: RepositoryChangeSnapshot?
    @State private var commits: [RepositoryCommit]?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("View", selection: $lens) {
                ForEach(Lens.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            Text(
                "Lexical index · \(indices.count)/\(paths.count) visible source files · \(indices.values.filter(\.partial).count) partial · capped inventory, not compiler resolution"
            )
            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if loading { DockLoadingIndicator("Reading repository") }
                    switch lens {
                    case .tests: ReviewTestExplorer()
                    case .dependencies, .impact: sourceMap
                    case .changes, .activity: changedFiles
                    case .history:
                        if let commits {
                            if commits.isEmpty { Text("No commits reported") }
                            ForEach(commits) { commit in RepositoryHistoryVolume(root: root, commit: commit) }
                        } else if !loading {
                            Text("History unavailable")
                        }
                    }
                }
            }
        }.dockPadding(12).frame(maxWidth: .infinity)
            .task {
                let inventory = await RepositoryService.projectFileInventory(path: root)
                let supported = ["swift", "py", "js", "ts", "tsx", "jsx"]
                let candidates = inventory.entries.filter {
                    !$0.isDirectory && supported.contains(($0.path as NSString).pathExtension.lowercased())
                }.map(\.path).sorted()
                guard !Task.isCancelled else { return }
                paths = candidates
                changes = await RepositoryService.changeSnapshot(path: root)
                commits = await RepositoryService.recentCommits(path: root)
                loading = false
                var batch: [String: RepositorySourceIndex] = [:]
                for file in candidates.prefix(80) {
                    guard !Task.isCancelled else { return }
                    if let document = await RepositoryService.loadDocument(path: root, filePath: file) {
                        batch[file] = await Task.detached(priority: .utility) {
                            RepositorySourceIndex(path: file, source: document.contents)
                        }.value
                    }
                    if batch.count == 8 {
                        indices.merge(batch) { _, new in new }
                        batch = [:]
                    }
                }
                indices.merge(batch) { _, new in new }
            }
    }

    @ViewBuilder private var changedFiles: some View {
        if let changes, changes.error == nil {
            if changes.files.isEmpty { Text("No local changes") }
            ForEach(changes.files) { file in
                if lens == .changes {
                    Text("\(file.isStaged ? "Staged" : "Working copy") · \(file.status.rawValue) · \(file.path)")
                } else if showsActivity {
                    Text(file.path).bold()
                    ReviewFileActivity(model: model, root: root, path: file.path).id(file.id)
                }
            }
            if lens == .activity && !showsActivity {
                Text("Worker activity unavailable outside the current session repository.")
            }
        } else if !loading {
            Text("Change status unavailable")
        }
    }

    @ViewBuilder private var sourceMap: some View {
        if let focus {
            Button("All source folders") { self.focus = nil }.buttonStyle(.dockLink)
            Text(focus).bold().textSelection(.enabled)
            if let index = indices[focus] {
                if lens == .impact {
                    let dependents = RepositorySourceIndex.dependents(of: focus, in: indices, inventory: Set(paths))
                    Text("Direct relative JS/TS imports").dockFont(.body, weight: .semibold)
                    if dependents.isEmpty { Text("No unique direct import found in the index") }
                    ForEach(dependents, id: \.self) { path in
                        Button(path) { self.focus = path }.buttonStyle(.dockLink)
                    }
                    let imported = Set(index.entries.filter(\.dependency).map(\.source))
                    Text("Files sharing a declared import · not inferred callers").dockFont(.metadata)
                    let related = indices.values.filter { file in
                        file.path != focus && file.entries.contains { $0.dependency && imported.contains($0.source) }
                    }.sorted { $0.path < $1.path }
                    if related.isEmpty { Text("No shared imports in indexed files") }
                    ForEach(related, id: \.path) { file in
                        Button(file.path) { self.focus = file.path }.buttonStyle(.dockLink)
                        ForEach(file.entries.filter { $0.dependency && imported.contains($0.source) }) { entry in
                            Text("\(entry.line)  \(entry.source)").textSelection(.enabled)
                        }
                    }
                } else {
                    if index.entries.isEmpty { Text("No supported declarations or imports found") }
                    ForEach(index.entries) { entry in
                        DisclosureGroup("\(entry.line) · \(entry.source)") {
                            Text("\(focus):\(entry.line) · \(entry.dependency ? "Import" : "Declaration")")
                                .textSelection(.enabled)
                            if let target = index.target(for: entry, inventory: Set(paths)) {
                                Button(target) { self.focus = target }.buttonStyle(.dockLink)
                            }
                        }
                    }
                }
            } else {
                Text("Not indexed or unavailable")
            }
        } else {
            let folders = Dictionary(grouping: paths) { ($0 as NSString).deletingLastPathComponent }
            if folders.isEmpty && !loading { Text("No supported source files in this inventory") }
            ForEach(folders.keys.sorted(), id: \.self) { folder in
                DisclosureGroup(folder.isEmpty ? "Repository root" : folder) {
                    ForEach(folders[folder] ?? [], id: \.self) { file in
                        Button((file as NSString).lastPathComponent) { focus = file }.buttonStyle(.dockLink)
                    }
                }
            }
        }
    }
}
