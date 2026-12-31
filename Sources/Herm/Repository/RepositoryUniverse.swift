import SwiftUI
import UniformTypeIdentifiers

struct RepositoryUniverse: View {
    let model: DockModel
    let root: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var details = PullRequestDetailStore.shared
    @State private var roots: [String] = []
    @State private var unavailable = Set<String>()
    @State private var snapshots: [String: RepositorySnapshot] = [:]
    @State private var selected: String?
    @State private var importing = false
    @State private var importError: String?
    @State private var refresh = 0
    @State private var browsing = false

    var body: some View {
        DockExpandedPage(
            title: "Repository universe", subtitle: "Local worktrees and linked repositories · read only",
            close: { dismiss() }
        ) {
            GeometryReader { proxy in
                let compact = proxy.size.width < 920
                let layout = compact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    VStack(alignment: .leading) {
                        HStack {
                            if compact {
                                Button(snapshots[selected ?? root]?.branch ?? "Repositories") { browsing = true }
                                    .buttonStyle(.dockSecondary).lineLimit(1)
                                    .dockPopover(isPresented: $browsing) {
                                        repositories.frame(width: 290, height: 350).dockMenuSurface()
                                    }
                            }
                            Button("Compare folder") { importing = true }.buttonStyle(.dockSecondary)
                            DockIconButton(icon: .arrowsClockwise, label: "Refresh repositories") { refresh += 1 }
                        }
                        if let importError { Text(importError).foregroundStyle(Color.dockWarning) }
                        if !compact { repositories }
                    }.dockPadding(12).frame(width: compact ? nil : 236)
                    Divider()
                    if let selected, let snapshot = snapshots[selected], snapshot.isGitRepository {
                        RepositoryCluster(model: model, root: selected, showsActivity: selected == root)
                            .id("\(refresh):\(selected)")
                    } else if let selected, !unavailable.contains(selected) {
                        DockLoadingIndicator("Reading repository").dockPadding(12).frame(
                            maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        DockEmptyState(
                            title: "Choose a repository", detail: "Select an available Git worktree.", icon: .folder
                        ) {
                            Button("Open folder…") { importing = true }.buttonStyle(.dockSecondary)
                        }.dockPadding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .dockFont(.body).background(Color.dockCanvas).frame(
            minWidth: 480, idealWidth: 1160, minHeight: 590, idealHeight: 760
        )
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else {
                importError = "Folder unavailable."
                return
            }
            add(url.standardizedFileURL.path)
            selected = url.standardizedFileURL.path
        }
        .task(id: refresh) {
            snapshots = [:]
            unavailable = []
            importError = nil
            add(root)
            selected = selected ?? root
            if let worktrees = await RepositoryService.worktrees(path: root, fresh: true) {
                guard !Task.isCancelled else { return }
                for tree in worktrees { add(tree.path) }
            } else {
                importError = "Worktree listing unavailable."
            }
        }
        .task(id: roots + [String(refresh)]) {
            for path in roots where snapshots[path] == nil {
                guard !Task.isCancelled else { return }
                let status = await RepositoryService.worktreeDetail(path: path, fresh: true)
                guard !Task.isCancelled else { return }
                if status.isGitRepository, status.path == path {
                    snapshots[path] = status
                } else {
                    unavailable.insert(path)
                }
            }
        }
    }

    private var repositories: some View {
        List(roots, id: \.self, selection: $selected) { path in
            repository(path).tag(path)
        }.scrollContentBackground(.hidden).onChange(of: selected) { browsing = false }
    }

    private func add(_ path: String) {
        if !roots.contains(path) { roots.append(path) }
    }

    private func repository(_ path: String) -> some View {
        let snapshot = snapshots[path]
        return VStack(alignment: .leading, spacing: 4) {
            Text(snapshot?.branch ?? (unavailable.contains(path) ? "Unavailable" : "Reading Git…")).bold()
            Text(path).lineLimit(2).truncationMode(.middle).help(path)
            Text(snapshot?.workingTreeSummary ?? "Status unavailable").dockFont(.metadata)
            Text(checks(path, snapshot)).dockFont(.metadata)
            let owners = sessions(path)
            if owners.isEmpty { Text("No linked session reported").dockFont(.metadata) }
            ForEach(owners, id: \.self) { Text($0).dockFont(.metadata) }
        }.dockPadding(.vertical, 6)
    }

    private func checks(_ path: String, _ snapshot: RepositorySnapshot?) -> String {
        guard let snapshot, !snapshot.isStale, let head = snapshot.headRevision else { return "Checks unavailable" }
        let checks = details.records.values.filter {
            $0.localPath == path && $0.headRevision == head && $0.checksAvailable
        }.flatMap(\.checks)
        guard !checks.isEmpty else { return "Checks unavailable" }
        let status =
            checks.contains(where: \.isFailure)
            ? "failed"
            : checks.contains(where: \.isPending)
                ? "pending"
                : checks.allSatisfy(\.isSuccess) ? "passed or neutral" : "unknown"
        return "Last reported checks: " + status
    }

    private func sessions(_ path: String) -> [String] {
        let store = WorkspaceStore.shared
        let gateways = GatewayWorkspaces.shared
        let models = [gateways.paneRuntime(nil) ?? model] + gateways.workspaces.map(\.model)
        let known = models.filter(\.sharesMacWorkspace).flatMap { runtime in
            runtime.sessions.map { (runtime, $0) }
        }
        let grouped = Dictionary(grouping: known) { $0.1.id }
        return known.compactMap { runtime, session in
            let scoped = runtime.workspaceIdentity(profileID: session.profileID, sessionID: session.id)
            let scopedPath = store.worktreePath(forSessionID: scoped) ?? store.projectPath(forSessionID: scoped)
            let rawPath =
                grouped[session.id]?.count == 1 && runtime.secondaryGatewaySettings == nil
                ? store.worktreePath(forSessionID: session.id) ?? store.projectPath(forSessionID: session.id) : nil
            let activePath = runtime.navigationSessionID == session.id ? runtime.sessionWorkspace?.repositoryPath : nil
            guard (activePath ?? scopedPath ?? rawPath) == path else { return nil }
            return runtime.gatewaySettings.name + " · " + session.displayTitle
        }
    }
}
