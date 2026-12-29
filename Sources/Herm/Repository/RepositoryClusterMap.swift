import SwiftUI

struct RepositoryClusterEmpty: View {
    var available = true
    let changes: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.badge.questionmark").font(.system(size: 42, weight: .light))
                .foregroundStyle(Color.dockSecondaryText).accessibilityHidden(true)
            DockEmptyState(
                title: available ? "No supported sources in this inventory" : "Source inventory unavailable",
                detail: available
                    ? "The map reads Swift, Python, JavaScript and TypeScript. Check Git changes for other files."
                    : "Check folder access and refresh the repository."
            ) {
                Button("View changes", action: changes).buttonStyle(.dockSecondary)
            }.frame(maxWidth: 280)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RepositoryClusterMap<Details: View>: View {
    let map: RepositoryUniverseMap
    let statuses: [String: String]?
    let showsActivity: Bool
    @Binding var focus: String?
    @Binding var query: String
    @Binding var activityOnly: Bool
    @Binding var folder: String?
    @ViewBuilder let details: (String) -> Details
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let matches = map.visible(folder: folder, query: query, activeOnly: activityOnly, statuses: statuses)
        GeometryReader { proxy in
            let narrow = proxy.size.width < 650
            let height = narrow ? min(145, proxy.size.height * 0.34) : 0
            let count = min(16, max(1, Int((proxy.size.height - height - (narrow ? 160 : 130)) / 32)))
            let selected = focus.flatMap { matches.firstIndex(of: $0) } ?? 0
            let start = selected / count * count
            let visible = Array(matches.dropFirst(start).prefix(count))
            VStack(spacing: 8) {
                if narrow { DockSearchField(placeholder: "Find a file or folder", text: $query) }
                HStack(spacing: 8) {
                    if map.folders.count > 1 {
                        Picker("Source folder", selection: $folder) {
                            Text("All folders").tag(String?.none)
                            ForEach(map.folders.keys.sorted(), id: \.self) { name in
                                Text("\(name.isEmpty ? "Root" : name) (\(map.folders[name]?.count ?? 0))")
                                    .tag(Optional(name))
                            }
                        }.labelsHidden().pickerStyle(.menu).frame(maxWidth: 150)
                    }
                    if !narrow { DockSearchField(placeholder: "Find a file or folder", text: $query) }
                    Toggle("Activity only", isOn: $activityOnly)
                        .help("Show Git changes and reported worker writes in the source inventory")
                    if !matches.isEmpty {
                        Text("\(start + 1)–\(start + visible.count) of \(matches.count)").monospacedDigit()
                        if matches.count > count {
                            DockIconButton(icon: .caretLeft, label: "Previous files") {
                                focus = matches[max(0, start - count)]
                            }.disabled(start == 0)
                            DockIconButton(icon: .caretRight, label: "Next files") {
                                focus = matches[min(matches.count - 1, start + count)]
                            }.disabled(start + count >= matches.count)
                        }
                    }
                }
                if matches.isEmpty {
                    DockEmptyState(title: "No matching sources", detail: availability) {
                        Button("Show all files") {
                            activityOnly = false
                            query = ""
                            folder = nil
                        }.buttonStyle(.dockSecondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let file = matches[selected]
                    let layout = narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                    layout {
                        VStack(spacing: 0) {
                            KnowledgeMapViewport(items: visible, selection: file, select: choose) { size in
                                RepositoryClusterTree(
                                    files: visible, selected: file, map: map, statuses: statuses, size: size,
                                    select: choose, openFolder: { folder = $0 })
                            }
                            Text(availability).font(.system(size: 11)).foregroundStyle(Color.dockSecondaryText)
                        }
                        Divider()
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                Text(file).fontWeight(.semibold).textSelection(.enabled)
                                if let status = statuses?[file] {
                                    Label(status, systemImage: "pencil").foregroundStyle(Color.dockWarning)
                                }
                                Divider()
                                details(file)
                            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        }.id(file).background(Color.dockSurface)
                            .frame(
                                width: narrow ? nil : min(300, proxy.size.width * 0.34), height: narrow ? height : nil)
                    }
                }
            }
        }.font(.system(size: 12)).foregroundStyle(Color.dockPrimaryText)
    }

    private func choose(_ path: String) {
        withAnimation(reduced ? nil : .dockEase(duration: 0.16)) { focus = path }
    }

    private var availability: String {
        let git = statuses == nil ? "Git unavailable" : "Git changes"
        let workers = showsActivity ? "Worker writes" : "Worker reports unavailable"
        return "\(git) · \(workers) · Arcs: relative imports on this page"
    }
}
