import SwiftUI

struct ResponseOutline: View {
    struct Passage: Identifiable, Equatable {
        let id: Int
        let title: String
        var lines: [String]
    }

    static func passages(_ text: String) -> [Passage] {
        var result = [Passage(id: 0, title: "Beginning", lines: [])]
        var fence: String?
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = String(trimmed.prefix(3))
                if fence == nil { fence = marker } else if marker == fence { fence = nil }
            }
            let level = line.prefix { $0 == "#" }.count
            if fence == nil, (1...6).contains(level), line.dropFirst(level).first == " " {
                let title = String(line.dropFirst(level + 1)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty {
                    result.append(Passage(id: result.count, title: title, lines: []))
                }
            }
            result[result.count - 1].lines.append(line)
        }
        return result.filter { !$0.lines.isEmpty }
    }

    let passages: [Passage]
    @State private var position: Int?
    @State private var previous: [Int] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DockModal(title: "Response outline", width: nil) {
            ScrollViewReader { proxy in
                HStack {
                    DockMenu(outlined: true) {
                        ForEach(passages) { passage in
                            Button(passage.title) {
                                if let current = position ?? passages.first?.id, current != passage.id {
                                    previous.append(current)
                                    proxy.scrollTo(passage.id, anchor: .top)
                                }
                            }
                        }
                    } label: {
                        DockMenuLabel("Jump to heading")
                    }
                    Button("Back") {
                        if let last = previous.popLast() { proxy.scrollTo(last, anchor: .top) }
                    }.buttonStyle(.dockSecondary).disabled(previous.isEmpty)
                }
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(passages) { passage in
                            NativeMarkdownMessageView(markdown: passage.lines.joined(separator: "\n")).id(passage.id)
                        }
                    }.scrollTargetLayout()
                }.scrollPosition(id: $position, anchor: .top)
            }
        } footer: {
            Spacer()
            Button("Close") { dismiss() }.buttonStyle(.dockSecondary)
        }.frame(width: 560, height: 460)
    }
}

struct TranscriptChapters {
    private(set) var groups: [UUID: Set<UUID>] = [:]
    private(set) var hidden: Set<UUID> = []

    mutating func collapse(after id: UUID, messages: [ChatMessage], streaming: UUID?) {
        guard let index = messages.firstIndex(where: { $0.id == id }), messages[index].role == .user else { return }
        var last = messages[index].timestamp
        var members = Set<UUID>()
        for message in messages.dropFirst(index + 1) {
            guard message.id != streaming, message.timestamp.timeIntervalSince(last) < 1800,
                !message.isError, message.systemEvent == nil, message.kanbanNotice == nil,
                groups[message.id] == nil, !hidden.contains(message.id)
            else { break }
            members.insert(message.id)
            last = message.timestamp
        }
        guard !members.isEmpty else { return }
        groups[id] = members
        hidden.formUnion(members)
    }

    mutating func expand(_ id: UUID) {
        if let members = groups.removeValue(forKey: id) { hidden.subtract(members) }
    }

    mutating func reveal(_ id: UUID) {
        if let parent = groups.first(where: { $0.value.contains(id) })?.key { expand(parent) }
    }
}
