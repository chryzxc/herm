import SwiftUI

struct SessionFailurePath {
    struct Event: Identifiable {
        let id: String
        let parent: String?
        let title: String
        let failed: Bool
        var start: Date?
        var end: Date?
    }

    let chain: [Event]
    let priorFailure: Event?

    init?(id: String, events: [Event]) {
        let grouped = Dictionary(grouping: events, by: \.id)
        let unique = grouped.compactMapValues { $0.count == 1 ? $0.first : nil }
        guard let failure = unique[id], failure.failed else { return nil }
        var visited = Set<String>()
        var chain: [Event] = []
        var current: Event? = failure
        while let event = current, visited.insert(event.id).inserted {
            chain.append(event)
            current = event.parent.flatMap { unique[$0] }
        }
        self.chain = chain
        guard let start = failure.start, let parent = failure.parent, unique[parent] != nil else {
            priorFailure = nil
            return
        }
        priorFailure = events.filter { event in
            guard let end = event.end, end < start, event.failed, !visited.contains(event.id) else { return false }
            return event.parent == parent && unique[event.id] != nil
        }.max { ($0.end ?? .distantPast) < ($1.end ?? .distantPast) }
    }
}

struct SessionFailurePathView: View {
    let path: SessionFailurePath
    let select: (String) -> Void
    var display: (String) -> String = { $0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Failure path").fontWeight(.semibold)
            ForEach(path.chain) { event in
                HStack(alignment: .firstTextBaseline) {
                    Text(event.id == path.chain.first?.id ? "Failed" : "Parent")
                        .foregroundStyle(Color.dockSecondaryText).frame(width: 52, alignment: .leading)
                    Button(display(event.title)) { select(event.id) }.lineLimit(2)
                }
            }
            Divider()
            if let earlier = path.priorFailure {
                Text("Possible link").fontWeight(.medium)
                Button(display(earlier.title)) { select(earlier.id) }.lineLimit(2)
                Text("This step failed earlier under the same parent. A causal link is not confirmed.")
                    .foregroundStyle(Color.dockSecondaryText)
            } else {
                Text("The recorded path shows ownership, not a confirmed cause.").foregroundStyle(
                    Color.dockSecondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
