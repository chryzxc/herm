import Combine
import SwiftUI

struct RepositoryCluster: View {
    enum Lens: String, CaseIterable {
        case dependencies = "Architecture"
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
    @State private var reports: [ReportedFileActivity] = []
    @State private var activityAvailable = false
    @State private var query = ""
    @State private var activityOnly = false
    @State private var folder: String?
    @State private var inventoryAvailable = true
    @State private var map: RepositoryUniverseMap?
    @State private var statuses: [String: String]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                DockSegmentedPicker(selection: $lens, options: lenses).fixedSize(horizontal: true, vertical: false)
                DockOptionPicker(selection: $lens, options: lenses)
            }.accessibilityLabel("View")
            Text(
                "Lexical index · \(indices.count)/\(paths.count) visible source files · \(indices.values.filter(\.partial).count) partial · capped inventory, not compiler resolution"
            )
            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            Divider()
            if lens == .dependencies || lens == .impact {
                if loading {
                    DockLoadingIndicator("Reading repository").frame(
                        maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if paths.isEmpty {
                    RepositoryClusterEmpty(available: inventoryAvailable) { lens = .changes }
                } else if let map {
                    architecture(map)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if loading { DockLoadingIndicator("Reading repository") }
                        switch lens {
                        case .tests: ReviewTestExplorer()
                        case .dependencies, .impact: EmptyView()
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
            }
        }.dockPadding(12).frame(maxWidth: .infinity)
            .onReceive(model.activityPresentation.$revision.combineLatest(model.$sessionWorkspace)) { _, workspace in
                let current = showsActivity && workspace?.repositoryPath == root
                if current != activityAvailable { activityAvailable = current }
                let workers = current ? model.sessionAgents + model.activeSubagents : []
                let next = workers.map { ReportedFileActivity(worker: $0.id, paths: $0.filesWritten) }
                if next != reports {
                    reports = next
                    map?.updateWorkers(root: root, reports: next)
                }
            }
            .task {
                let inventory = await RepositoryService.projectFileInventory(path: root)
                let supported = ["swift", "py", "js", "ts", "tsx", "jsx"]
                let candidates = inventory.entries.filter {
                    !$0.isDirectory && supported.contains(($0.path as NSString).pathExtension.lowercased())
                }.map(\.path).sorted()
                guard !Task.isCancelled else { return }
                paths = candidates
                inventoryAvailable = inventory.completeDirectories.contains("")
                let snapshot = await RepositoryService.changeSnapshot(path: root)
                guard !Task.isCancelled else { return }
                changes = snapshot
                if snapshot.error == nil {
                    statuses = Dictionary(grouping: snapshot.files, by: \.path).mapValues { changes in
                        changes.map { ($0.isStaged ? "Staged " : "") + $0.status.rawValue }.joined(separator: ", ")
                    }
                } else {
                    statuses = nil
                }
                let history = await RepositoryService.recentCommits(path: root)
                guard !Task.isCancelled else { return }
                commits = history
                map = RepositoryUniverseMap(paths: candidates, indices: [:], root: root, reports: reports)
                loading = false
                var batch: [String: RepositorySourceIndex] = [:]
                for file in candidates.prefix(80) {
                    guard !Task.isCancelled else { return }
                    if let document = await RepositoryService.loadDocument(path: root, filePath: file) {
                        batch[file] = await Task.detached(priority: .utility) {
                            RepositorySourceIndex(path: file, source: document.contents)
                        }.value
                    }
                    guard !Task.isCancelled else { return }
                    if batch.count == 8 {
                        map?.include(batch)
                        indices.merge(batch) { _, new in new }
                        batch = [:]
                    }
                }
                map?.include(batch)
                indices.merge(batch) { _, new in new }
            }
    }

    private var lenses: [(value: Lens, title: String)] { Lens.allCases.map { ($0, $0.rawValue) } }

    private func architecture(_ map: RepositoryUniverseMap) -> some View {
        RepositoryClusterMap(
            map: map, statuses: statuses, showsActivity: activityAvailable,
            focus: $focus, query: $query, activityOnly: $activityOnly, folder: $folder
        ) { file in
            if activityAvailable { ReviewFileActivity(model: model, root: root, path: file).id(file) }
            sourceDetails(file, map: map)
        }
    }

    private func visit(_ file: String) {
        query = ""
        folder = nil
        activityOnly = false
        focus = file
    }

    @ViewBuilder private var changedFiles: some View {
        if let changes, changes.error == nil {
            if changes.files.isEmpty { Text("No local changes") }
            ForEach(changes.files) { file in
                if lens == .changes {
                    Text("\(file.isStaged ? "Staged" : "Working copy") · \(file.status.rawValue) · \(file.path)")
                } else if activityAvailable {
                    Text(file.path).bold()
                    ReviewFileActivity(model: model, root: root, path: file.path).id(file.id)
                }
            }
            if lens == .activity && !activityAvailable {
                Text("Worker activity unavailable outside the current session repository.")
            }
        } else if !loading {
            Text("Change status unavailable")
        }
    }

    @ViewBuilder private func sourceDetails(_ focus: String, map: RepositoryUniverseMap) -> some View {
        Group {
            if let index = indices[focus] {
                if lens == .impact {
                    let dependents = map.imports.compactMap { $0.value.contains(focus) ? $0.key : nil }.sorted()
                    Text("Direct relative JS/TS imports").dockFont(.body, weight: .semibold)
                    if dependents.isEmpty { Text("No unique direct import found in the index") }
                    ForEach(dependents, id: \.self) { path in
                        Button(path) { visit(path) }.buttonStyle(.dockLink)
                    }
                    let imported = Set(index.entries.filter(\.dependency).map(\.source))
                    Text("Files sharing a declared import · not inferred callers").dockFont(.metadata)
                    let related = indices.values.filter { file in
                        file.path != focus && file.entries.contains { $0.dependency && imported.contains($0.source) }
                    }.sorted { $0.path < $1.path }
                    if related.isEmpty { Text("No shared imports in indexed files") }
                    ForEach(related, id: \.path) { file in
                        Button(file.path) { visit(file.path) }.buttonStyle(.dockLink)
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
                            if let target = index.target(for: entry, inventory: map.inventory) {
                                Button(target) { visit(target) }.buttonStyle(.dockLink)
                            }
                        }
                    }
                }
            } else {
                Text("Not indexed or unavailable")
            }
        }.id(focus)
    }
}
