import SwiftUI

/// A graph of declarations, separate from the check runs (which may have matrix-specific display names).
struct WorkflowGraph: View {
    let edges: [WorkflowEdge]
    @State private var selected: String?

    var body: some View {
        let workflows = Dictionary(grouping: edges, by: \.source)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(workflows.keys.sorted(), id: \.self) { source in
                let rows = workflows[source] ?? []
                let jobs = Set(rows.map(\.job)).sorted()
                Text(source).font(.caption).foregroundStyle(Color.dockSecondaryText)
                ForEach(jobs, id: \.self) { job in
                    let inputs = rows.filter { $0.job == job }.map(\.needs).sorted()
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .trailing, spacing: 6) {
                            ForEach(inputs, id: \.self) { dependency in
                                node(dependency, source: source)
                            }
                        }.frame(maxWidth: .infinity, alignment: .trailing)
                        Image(systemName: "arrow.right").accessibilityLabel("required by")
                        node(job, source: source).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let selected, selected.hasPrefix(source + ":") {
                    let name = String(selected.dropFirst(source.count + 1))
                    let downstream = rows.filter { $0.needs == name }.map(\.job).sorted()
                    let upstream = rows.filter { $0.job == name }.map(\.needs).sorted()
                    Text(name).font(.body.weight(.semibold))
                    if !upstream.isEmpty { Text("Needs: " + upstream.joined(separator: ", ")) }
                    if !downstream.isEmpty { Text("Required by: " + downstream.joined(separator: ", ")) }
                }
            }
        }
    }

    private func node(_ name: String, source: String) -> some View {
        let key = source + ":" + name
        return Button(name) { selected = selected == key ? nil : key }
            .buttonStyle(.dockSecondary).accessibilityValue(selected == key ? "Selected" : "")
    }
}
