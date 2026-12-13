import AppKit
import SwiftUI

/// VS Code-style project explorer: folders-first tree with indent guides, git
/// status decorations, filter, and context actions. Opening a file pushes the
/// code workspace in place, or hands it to `onOpenFile` for a separate pane.
struct SessionFilesView: View {
    let projectPath: String?
    let onRefresh: () async -> Void
    var scope: SessionRepositoryScope? = nil
    var isCompact = false
    var onOpenFile: ((SessionRepositoryScope, RepositoryFileDocument) -> Void)? = nil
    var gateway: GatewaySource? = nil

    struct GatewaySource {
        let client: HermesRPCClientProtocol
        let profile: String?
        let workspace: String
        let directory: HermesGatewayDirectory
    }

    @State private var inventoryIdentity: String?
    @Environment(\.chatContextRouter) private var contextRouter
    @State private var fileIndex = ExplorerTreeIndex.empty
    @State private var inventoryID = UUID()
    @State private var gitStatus: [String: RepositoryFileStatus] = [:]
    @State private var gitFolderStatus: [String: RepositoryFileStatus] = [:]
    @State private var expandedDirectories = Set<String>()
    @State private var document: RepositoryFileDocument?
    @State private var isLoading = false
    @State private var isRefreshing = false
    @State private var isOpeningFile = false
    @State private var error: String?
    @State private var filterText = ""
    @State private var selectedPath: String?
    private struct FileSearch: Equatable, Sendable {
        let index: ExplorerTreeIndex
        let query: String

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.index === rhs.index && lhs.query == rhs.query }
    }

    @State private var searchResult: (FileSearch, ExplorerVisibleTree.Result)?
    @State private var submittedSearch: FileSearch?
    @State private var visibleTree = ExplorerVisibleTree()
    @State private var showsGeneratedFiles = false
    @State private var openRequestID = UUID()

    private var presentationIdentity: String {
        (gateway?.workspace ?? contextRouter?.model.map { WorkspaceIdentity.session($0) } ?? scope?.identity ?? "local")
            + ":files:"
            + (projectPath ?? "")
    }
    private func savePresentation() {
        WorkspacePresentationStore.shared.saveReferences(
            ExplorerPresentation(
                selected: selectedPath, openFile: document?.path,
                expandedDirectories: Array(expandedDirectories.sorted().prefix(200))), identity: presentationIdentity)
    }
    private static let indentWidth: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let document, let projectPath, onOpenFile == nil {
                RepositoryCodeWorkspaceView(
                    repositoryPath: projectPath,
                    document: document,
                    onClose: { self.document = nil },
                    onSave: { draft, expected in
                        guard
                            await RepositoryService.saveDocument(
                                path: projectPath, filePath: document.path, contents: draft, expectedContents: expected)
                        else { return false }
                        await onRefresh()
                        await reloadGitStatus()
                        return true
                    }
                )
                .dockPadding(.vertical, 8)
            } else if projectPath != nil {
                explorer
            } else {
                SessionProjectRequiredState()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: "\(presentationIdentity):\(showsGeneratedFiles)") {
            let identity = presentationIdentity
            let saved = WorkspacePresentationStore.shared.loadReferences(ExplorerPresentation.self, identity: identity)
            selectedPath = saved?.selected
            expandedDirectories = Set((saved?.expandedDirectories ?? []).filter(RepositoryService.isSafeRelativePath))
            await reload()
            guard !Task.isCancelled, presentationIdentity == identity else { return }
            if gateway == nil, onOpenFile == nil, document == nil, let file = saved?.openFile, let projectPath,
                RepositoryService.isSafeRelativePath(file)
            {
                let loaded = await RepositoryService.loadDocument(path: projectPath, filePath: file)
                guard !Task.isCancelled, presentationIdentity == identity else { return }
                document = loaded
                if loaded == nil {
                    error = "The previously open file is unavailable. Choose another file or refresh Explorer."
                }
            }
        }
        .onChange(of: selectedPath) { _, _ in savePresentation() }
        .onChange(of: document?.path) { _, _ in savePresentation() }
        .onChange(of: expandedDirectories) { _, _ in savePresentation() }
        .onChange(of: scope?.identity ?? projectPath ?? "") { _, _ in
            openRequestID = UUID()
            isOpeningFile = false
            document = nil
            selectedPath = nil
            error = nil
        }
    }

    // MARK: Tree

    private var explorer: some View {
        VStack(alignment: .leading, spacing: 0) {
            explorerHeader
            filterField
            if let error {
                DockIconLabel(error, icon: .warning)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
                    .lineLimit(2)
                    .dockPadding(.horizontal, 8)
                    .dockPadding(.bottom, 6)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if isLoading, fileIndex.entries.isEmpty {
                        HStack(spacing: 7) {
                            DockLoadingIndicator().controlSize(.small)
                            Text("Loading files…")
                        }
                        .dockFont(.body)
                        .foregroundStyle(Color.dockMetadataText)
                        .dockPadding(12)
                    } else if fileIndex.entries.isEmpty {
                        empty(
                            .folder, "No files to show",
                            gateway != nil || showsGeneratedFiles
                                ? "The selected project folder has no readable files."
                                : "Generated folders are hidden. Use Explorer options to show them.")
                    } else if let search = largeTreeSearch, searchResult?.0 != search {
                        DockLoadingIndicator().accessibilityLabel("Searching files")
                            .dockPadding(12)
                    } else if visibleTreeResult.entries.isEmpty {
                        Text("No files match “\(filterText)”")
                            .dockFont(.body)
                            .foregroundStyle(Color.dockMetadataText)
                            .dockPadding(12)
                    } else {
                        ForEach(visibleTreeResult.entries) { entry in
                            row(entry)
                        }
                    }
                }
                .dockPadding(.bottom, 8)
            }
        }
        .task(id: largeTreeSearch) {
            guard let search = largeTreeSearch, searchResult?.0 != search else { return }
            do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
            guard let result = await ExplorerVisibleTree.search(index: search.index, query: search.query),
                !Task.isCancelled, largeTreeSearch == search
            else { return }
            searchResult = (search, result)
            if submittedSearch == search {
                submittedSearch = nil
                if let first = result.firstFile { open(first) }
            }
        }
        .onChange(of: largeTreeSearch) { _, search in
            if submittedSearch != search { submittedSearch = nil }
            if search == nil { searchResult = nil }
        }
    }

    private func row(_ entry: ProjectFileEntry) -> some View {
        let isExpanded = !filterQuery.isEmpty || expandedDirectories.contains(entry.path)
        let isSelected = selectedPath == entry.path && !entry.isDirectory
        let status = entry.isDirectory ? gitFolderStatus[entry.path] : gitStatus[entry.path]
        return Button {
            entry.isDirectory ? toggle(entry.path) : open(entry)
        } label: {
            HStack(spacing: 5) {
                Group {
                    if entry.isDirectory {
                        DockIcon(isExpanded ? .caretDown : .caretRight)
                            .dockFont(.metadata, weight: .bold)
                            .foregroundStyle(Color.dockSecondaryText)
                    }
                }
                .frame(width: 12)
                if entry.isDirectory {
                    DockIcon(isExpanded ? .folderOpen : .folderSimple, weight: .fill)
                        .dockFont(.navigation)
                        .foregroundStyle(Color.dockFolder.opacity(0.85))
                        .frame(width: 16)
                } else {
                    ExplorerFileIcon(path: entry.path, size: 13).frame(width: 16)
                }
                highlightedName(entry)
                    .dockFont(.body)
                    .foregroundStyle(status.map(Self.color(for:)) ?? Color.dockPrimaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(status == .deleted)
                Spacer(minLength: 4)
                if isOpeningFile && selectedPath == entry.path {
                    DockLoadingIndicator().controlSize(.mini)
                } else if let status {
                    if entry.isDirectory {
                        Circle().fill(Self.color(for: status)).frame(width: 5, height: 5).dockPadding(.trailing, 3)
                    } else {
                        Text(Self.letter(for: status))
                            .dockFont(.metadata, weight: .semibold, design: .monospaced)
                            .foregroundStyle(Self.color(for: status))
                    }
                }
            }
            .dockPadding(.leading, CGFloat(entry.depth) * Self.indentWidth + 6)
            .dockPadding(.trailing, 10)
            .frame(maxWidth: .infinity, minHeight: ExplorerWorkspaceMetrics.treeRowHeight, alignment: .leading)
            .background(alignment: .leading) { indentGuides(depth: entry.depth) }
            .background { ExplorerRowBackground(isSelected: isSelected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .disabled(isOpeningFile && !entry.isDirectory)
        .help(entry.path)
        .accessibilityLabel(
            entry.isDirectory ? "\(isExpanded ? "Collapse" : "Expand") \(entry.path)" : "Open \(entry.path)"
        )
        .contextMenu { contextMenu(for: entry) }
    }

    private func indentGuides(depth: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<depth, id: \.self) { _ in
                Color.dockBorderLight
                    .frame(width: DockLayout.hairline)
                    .dockPadding(.leading, Self.indentWidth - DockLayout.hairline)
            }
        }
        .dockPadding(.leading, 6)
    }

    private func highlightedName(_ entry: ProjectFileEntry) -> Text {
        let name = entryName(entry)
        guard !filterQuery.isEmpty, let range = name.range(of: filterQuery, options: .caseInsensitive) else {
            return Text(name)
        }
        var attributed = AttributedString(name)
        if let lower = AttributedString.Index(range.lowerBound, within: attributed),
            let upper = AttributedString.Index(range.upperBound, within: attributed)
        {
            attributed[lower..<upper].foregroundColor = .dockAccent
            attributed[lower..<upper].font = .system(size: 12.5, weight: .bold)
        }
        return Text(attributed)
    }

    @ViewBuilder
    private func contextMenu(for entry: ProjectFileEntry) -> some View {
        if entry.isDirectory {
            Button(expandedDirectories.contains(entry.path) ? "Collapse" : "Expand") { toggle(entry.path) }
        } else {
            Button("Open") { open(entry) }
        }
        Divider()
        Button("Copy Relative Path") { copy(entry.path) }
        Button("Copy Path") { copy(absoluteURL(entry)?.path ?? entry.path) }
        if gateway == nil {
            Divider()
            Button("Reveal in Finder") { absoluteURL(entry).map { ExternalOpen.reveal([$0]) } }
            if !entry.isDirectory {
                Button("Open in Default App") { absoluteURL(entry).map(ExternalOpen.open) }
            }
        }
    }

    // MARK: Header

    private var explorerHeader: some View {
        HStack(spacing: 4) {
            Text(projectName.uppercased())
                .dockFont(.metadata, weight: .bold)
                .tracking(0.6)
                .foregroundStyle(Color.dockPrimaryText)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            ExplorerToolbarButton(icon: .arrowsInLineVertical, help: "Collapse all folders") {
                expandedDirectories.removeAll()
            }
            .disabled(expandedDirectories.isEmpty)
            ExplorerToolbarButton(
                icon: .arrowClockwise, help: gateway == nil ? "Refresh files and git status" : "Refresh files",
                isBusy: isRefreshing
            ) {
                Task { await refresh() }
            }
            .disabled(isRefreshing)
            if gateway == nil {
                DockMenu {
                    Button {
                        showsGeneratedFiles.toggle()
                    } label: {
                        Label("Show generated files", icon: showsGeneratedFiles ? .eye : .eyeSlash)
                    }
                    Button {
                        projectPath.map { ExternalOpen.reveal([URL(fileURLWithPath: $0)]) }
                    } label: {
                        Label("Reveal project in Finder", icon: .folderOpen)
                    }
                } label: {
                    ExplorerToolbarIcon(icon: .dotsThree)
                }
                // `.borderlessButton` drops custom-shape labels on macOS.
                .buttonStyle(.dockHover)
                .fixedSize()
                .dockHoverTip("Explorer options", edge: .leading)
                .accessibilityLabel("Explorer options")
            }
        }
        .frame(height: ExplorerWorkspaceMetrics.headerHeight)
    }

    private var filterField: some View {
        HStack(spacing: 7) {
            DockIcon(.magnifyingGlass)
                .dockFont(.body, weight: .medium)
                .foregroundStyle(Color.dockMetadataText)
            DockTextField("Search files by name", text: $filterText)
                .textFieldStyle(.plain)
                .dockFont(.body)
                .foregroundStyle(Color.dockPrimaryText)
                .onSubmit {
                    if let search = largeTreeSearch, searchResult?.0 != search {
                        submittedSearch = search
                    } else if let first = visibleTreeResult.firstFile {
                        open(first)
                    }
                }
            if !filterText.isEmpty {
                Text(isSearchingLargeTree ? "…" : "\(visibleTreeResult.fileCount)")
                    .dockFont(.metadata, weight: .regular, design: .monospaced)
                    .foregroundStyle(Color.dockMetadataText)
                Button {
                    filterText = ""
                } label: {
                    DockIcon(.xCircle, weight: .fill).dockFont(.body)
                }
                .buttonStyle(.dockHover)
                .foregroundStyle(Color.dockMetadataText)
                .accessibilityLabel("Clear file filter")
            }
        }
        .dockPadding(.horizontal, 9)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: DockLayout.controlRadius - 1, style: .continuous).dockSurfaceFill(
                Color.dockSurface2.opacity(0.72))
        )
        .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius - 1, style: .continuous))
        .dockPadding(.bottom, 8)
    }

    // MARK: Git status

    nonisolated static func folderStatuses(_ files: [String: RepositoryFileStatus]) -> [String: RepositoryFileStatus] {
        var folders: [String: RepositoryFileStatus] = [:]
        for (path, status) in files {
            var parent = path[...]
            let rollup = status == .renamed ? .modified : status
            while let separator = parent.lastIndex(of: "/") {
                parent = parent[..<separator]
                let key = String(parent)
                let current = folders[key]
                if current == nil || rollup == .conflicted || (rollup == .modified && current != .conflicted) {
                    folders[key] = rollup
                }
            }
        }
        return folders
    }

    static func letter(for status: RepositoryFileStatus) -> String {
        switch status {
        case .modified: "M"
        case .added: "A"
        case .deleted: "D"
        case .renamed: "R"
        case .untracked: "U"
        case .conflicted: "!"
        case .unknown: "?"
        }
    }

    static func color(for status: RepositoryFileStatus) -> Color {
        switch status {
        case .modified: DockCategoryTone.modified.color
        case .renamed: DockCategoryTone.renamed.color
        case .added, .untracked: .dockSuccess
        case .deleted, .conflicted: .dockDestructive
        case .unknown: .dockSecondaryText
        }
    }

    /// Git reports root-relative paths; the explorer lists project-relative ones.
    static func projectRelativeStatus(_ files: [RepositoryFileChange], projectPrefix: String) -> [String:
        RepositoryFileStatus]
    {
        var result: [String: RepositoryFileStatus] = [:]
        // Worktree status first so it wins over the staged entry for the same path.
        for file in files.sorted(by: { !$0.isStaged && $1.isStaged }) where file.path.hasPrefix(projectPrefix) {
            let path = String(file.path.dropFirst(projectPrefix.count))
            if result[path] == nil { result[path] = file.status }
        }
        return result
    }

    // MARK: Data

    private var projectName: String {
        projectPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Explorer"
    }

    private var filterQuery: String {
        filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var largeTreeSearch: FileSearch? {
        let query = filterQuery
        guard fileIndex.entries.count >= 1_000, !query.isEmpty else { return nil }
        return FileSearch(index: fileIndex, query: query)
    }

    private var isSearchingLargeTree: Bool {
        guard let search = largeTreeSearch else { return false }
        return searchResult?.0 != search
    }

    private var visibleTreeResult: ExplorerVisibleTree.Result {
        if let search = largeTreeSearch {
            if let result = searchResult, result.0 == search { return result.1 }
            return .init(entries: [], fileCount: 0, firstFile: nil)
        }
        return visibleTree.resolve(index: fileIndex, expanded: expandedDirectories, query: filterText)
    }

    /// Folders before files at every level, each group in Finder order.
    nonisolated static func foldersFirst(_ entries: [ProjectFileEntry]) -> [ProjectFileEntry] {
        let parts = entries.map { $0.path.split(separator: "/").map(String.init) }
        let order = entries.indices.sorted { a, b in
            let x = parts[a]
            let y = parts[b]
            for index in 0..<min(x.count, y.count) where x[index] != y[index] {
                let xIsFolder = index < x.count - 1 || entries[a].isDirectory
                let yIsFolder = index < y.count - 1 || entries[b].isDirectory
                if xIsFolder != yIsFolder { return xIsFolder }
                return x[index].localizedStandardCompare(y[index]) == .orderedAscending
            }
            return x.count < y.count
        }
        return order.map { entries[$0] }
    }

    private func entryName(_ entry: ProjectFileEntry) -> String {
        entry.path.split(separator: "/").last.map(String.init) ?? entry.path
    }

    private func absoluteURL(_ entry: ProjectFileEntry) -> URL? {
        projectPath.map { URL(fileURLWithPath: $0).appendingPathComponent(entry.path) }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func toggle(_ path: String) {
        if expandedDirectories.contains(path) {
            expandedDirectories.remove(path)
            return
        }
        expandedDirectories.insert(path)
        Task { await loadChildren(of: path) }
    }

    /// The initial scan is budgeted, so a folder may arrive without its
    /// children. Load the folder's own level on expand, like VS Code.
    private func loadChildren(of directory: String) async {
        guard let projectPath else { return }
        let inventory = inventoryID
        let includeGenerated = showsGeneratedFiles
        let listing = await directoryChildren(
            projectPath: projectPath, directory: directory, includeGenerated: includeGenerated)
        guard !Task.isCancelled, inventoryID == inventory, showsGeneratedFiles == includeGenerated,
            expandedDirectories.contains(directory)
        else { return }
        switch listing {
        case .listed(let children):
            error = nil
            await mergeChildren(children, inventory: inventory)
        case .unavailable(let message):
            error = message
        }
    }

    enum DirectoryListing: Sendable {
        case listed([ProjectFileEntry])
        case unavailable(String)
    }

    private func directoryChildren(
        projectPath: String, directory: String, includeGenerated: Bool
    ) async -> DirectoryListing {
        let unavailable = "Could not read \(directory)."
        guard !Task.isCancelled, RepositoryService.isSafeRelativePath(directory) else {
            return .unavailable(unavailable)
        }
        if let gateway {
            do {
                let listed = try await HermesControlRPC(client: gateway.client)
                    .gatewayDirectory(
                        path: Self.childPath(root: projectPath, relative: directory), profileID: gateway.profile)
                return .listed(Self.gatewayEntries(listed, parent: directory))
            } catch {
                return .unavailable(HermesDiagnosticsService.safeSummary(error.localizedDescription))
            }
        }
        guard
            let children = await RepositoryService.projectDirectory(
                path: projectPath, directory: directory, includeGenerated: includeGenerated)
        else { return .unavailable(unavailable) }
        return .listed(children)
    }

    private func mergeChildren(_ children: [ProjectFileEntry], inventory: UUID) async {
        guard !children.isEmpty else { return }
        while !Task.isCancelled, inventoryID == inventory {
            let current = fileIndex
            let merged = await Task.detached(priority: .utility) { () -> ExplorerTreeIndex? in
                var known = Set(current.entries.map(\.id))
                let missing = children.filter { known.insert($0.id).inserted }
                return missing.isEmpty ? nil : ExplorerTreeIndex(Self.foldersFirst(current.entries + missing))
            }.value
            guard !Task.isCancelled, inventoryID == inventory else { return }
            guard fileIndex === current else { continue }
            if let merged { fileIndex = merged }
            return
        }
    }

    private func open(_ entry: ProjectFileEntry) {
        guard let projectPath else { return }
        if let gateway {
            selectedPath = entry.path
            let path = Self.childPath(root: projectPath, relative: entry.path)
            SessionMessageTabs.shared.open(.file(URL(fileURLWithPath: path)), in: gateway.workspace)
            return
        }
        let requestID = UUID()
        openRequestID = requestID
        let requestedScope = scope
        Task {
            isOpeningFile = true
            selectedPath = entry.path
            error = nil
            let loaded = await RepositoryService.loadDocument(path: projectPath, filePath: entry.path)
            guard openRequestID == requestID else { return }
            isOpeningFile = false
            guard let loaded else {
                error = "\(entryName(entry)) can't be shown. Only UTF-8 text files up to 256 KB open inline."
                return
            }
            if let onOpenFile, let requestedScope {
                onOpenFile(requestedScope, loaded)
            } else {
                document = loaded
            }
        }
    }

    private func refresh() async {
        guard projectPath != nil else { return }
        isRefreshing = true
        await onRefresh()
        await reload()
        isRefreshing = false
    }

    private func reload() async {
        let inventory = UUID()
        inventoryID = inventory
        let identity = presentationIdentity
        let changedProject = inventoryIdentity != identity
        if changedProject {
            inventoryIdentity = identity
            fileIndex = .empty
            gitStatus = [:]
            gitFolderStatus = [:]
            error = nil
        }
        guard let projectPath else {
            fileIndex = .empty
            isLoading = false
            return
        }
        isLoading = true
        let includeGenerated = showsGeneratedFiles
        let initial: [ProjectFileEntry]?
        var completeDirectories: Set<String> = []
        var loadError: String?
        if let gateway {
            if !changedProject {
                do {
                    let directory = try await HermesControlRPC(client: gateway.client)
                        .gatewayDirectory(path: projectPath, profileID: gateway.profile)
                    initial = Self.gatewayEntries(directory)
                } catch {
                    initial = nil
                    loadError = HermesDiagnosticsService.safeSummary(error.localizedDescription)
                }
            } else {
                initial = Self.gatewayEntries(gateway.directory)
            }
        } else {
            let project = await RepositoryService.projectFileInventory(
                path: projectPath, includeGenerated: includeGenerated)
            completeDirectories = project.completeDirectories
            initial = project.entries
            if !completeDirectories.contains("") { loadError = "Could not read the project folder." }
        }
        let sorted = await Task.detached(priority: .utility) {
            initial.map { ExplorerTreeIndex(Self.foldersFirst($0)) }
        }.value
        guard !Task.isCancelled, inventoryID == inventory, showsGeneratedFiles == includeGenerated else { return }
        if let sorted { fileIndex = sorted }
        isLoading = false
        error = loadError
        guard loadError == nil else { return }

        let restored = await Self.restoreDirectories(expandedDirectories, alreadyListed: completeDirectories) {
            await directoryChildren(projectPath: projectPath, directory: $0, includeGenerated: includeGenerated)
        }
        guard !Task.isCancelled, inventoryID == inventory, showsGeneratedFiles == includeGenerated else { return }
        var children: [ProjectFileEntry] = []
        for (directory, listing) in restored where expandedDirectories.contains(directory) {
            switch listing {
            case .listed(let entries): children += entries
            case .unavailable(let message): if error == nil { error = message }
            }
        }
        await mergeChildren(children, inventory: inventory)
        guard !Task.isCancelled, inventoryID == inventory else { return }
        await reloadGitStatus(inventory: inventory)
    }

    static func restoreDirectories(
        _ expanded: Set<String>, alreadyListed: Set<String>,
        read: @escaping @MainActor @Sendable (String) async -> DirectoryListing
    ) async -> [String: DirectoryListing] {
        let missing = expanded.subtracting(alreadyListed)
        guard !missing.isEmpty, !Task.isCancelled else { return [:] }
        return await withTaskGroup(of: (String, DirectoryListing).self) { group in
            var paths = missing.makeIterator()
            for _ in 0..<4 {
                guard let path = paths.next() else { break }
                group.addTask { (path, await read(path)) }
            }
            var listings: [String: DirectoryListing] = [:]
            for await (path, listing) in group {
                listings[path] = listing
                if !Task.isCancelled, let next = paths.next() { group.addTask { (next, await read(next)) } }
            }
            return listings
        }
    }

    private func reloadGitStatus(inventory: UUID? = nil) async {
        let inventory = inventory ?? inventoryID
        guard gateway == nil, let projectPath, let root = RepositoryService.repositoryRoot(projectPath) else {
            gitStatus = [:]
            gitFolderStatus = [:]
            return
        }
        let snapshot = await RepositoryService.changeSnapshot(path: projectPath)
        let project = URL(fileURLWithPath: projectPath).standardizedFileURL.path
        let prefix = project.hasPrefix(root + "/") ? String(project.dropFirst(root.count + 1)) + "/" : ""
        let statuses = Self.projectRelativeStatus(snapshot.files, projectPrefix: prefix)
        let folders = await Task.detached(priority: .utility) { Self.folderStatuses(statuses) }.value
        guard !Task.isCancelled, inventoryID == inventory else { return }
        gitStatus = statuses
        gitFolderStatus = folders
    }

    static func gatewayEntries(_ directory: HermesGatewayDirectory, parent: String = "") -> [ProjectFileEntry] {
        let depth = parent.split(separator: "/").count
        return directory.entries.compactMap { entry in
            guard entry.name != ".", !entry.name.contains("/"), RepositoryService.isSafeRelativePath(entry.name) else {
                return nil
            }
            let path = parent.isEmpty ? entry.name : parent + "/" + entry.name
            return ProjectFileEntry(path: path, depth: depth, isDirectory: entry.isDirectory)
        }
    }

    private static func childPath(root: String, relative: String) -> String {
        root + (root.hasSuffix("/") ? "" : "/") + relative
    }

    private func empty(_ icon: Ph, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DockIconLabel(title, icon: icon).dockFont(.body, weight: .semibold)
            Text(detail).dockFont(.body).foregroundStyle(Color.dockMetadataText)
        }
        .foregroundStyle(Color.dockPrimaryText)
        .dockPadding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ExplorerRowBackground: View {
    let isSelected: Bool
    @State private var isHovered = false

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .dockSelectionFill(
                isSelected,
                fallback: isSelected
                    ? Color.dockAccent.opacity(0.16)
                    : isHovered ? Color.dockSurface4.opacity(0.55) : .clear
            )
            .onHover { isHovered = $0 }
    }
}
