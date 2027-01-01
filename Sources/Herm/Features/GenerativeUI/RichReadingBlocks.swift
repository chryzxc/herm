import SwiftUI

struct RichCallout: Codable, Equatable, Sendable {
    enum Tone: String, Codable, CaseIterable, Sendable {
        case note, tip, important, warning, caution

        var icon: Ph {
            switch self {
            case .note: .info
            case .tip: .lightbulb
            case .important: .bookmarkSimple
            case .warning: .warning
            case .caution: .warningOctagon
            }
        }
    }

    let tone: Tone
    let body: String

    func validate() -> Bool {
        !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && body.utf8.count <= 16_384
    }

    var plainText: String { tone.rawValue.capitalized + "\n" + body }
}

struct RichFacts: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let label: String
        let value: String
    }

    enum Style: String, Codable, Sendable {
        case habit, shortlist, order, seating, spelling, packing, status
        case month, week, quiz, match, bilingual, quote, chat, pros, swimlane, org, breadcrumb, release, recipe,
            contacts, tabs
        case flashcards, glossary, agenda, route, shortcuts, palette, kanban, quadrant, revisions, walkthrough
    }
    let items: [Item]
    var style: Style?

    func validate() -> Bool {
        guard (1...100).contains(items.count) else { return false }
        switch style {
        case .habit:
            guard items.allSatisfy({ $0.value.wholeMatch(of: /[01-]{7}/) != nil }) else { return false }
        case .seating:
            guard Dictionary(grouping: items, by: \.label).values.allSatisfy({ $0.count <= 8 }) else { return false }
        case .spelling:
            guard items.allSatisfy({ $0.value.count <= 24 && $0.value.allSatisfy(\.isLetter) }) else { return false }
        case .status:
            guard items.allSatisfy({ ["Operational", "Degraded", "Outage", "Unknown"].contains($0.value) }) else {
                return false
            }
        case .order, .shortlist: guard items.count >= 2 else { return false }
        case .month:
            guard Set(items.map { $0.label.prefix(7) }).count == 1,
                items.allSatisfy({ Self.date($0.label) != nil })
            else { return false }
        case .week: guard items.count == 7 else { return false }
        case .match:
            guard (2...10).contains(items.count), Set(items.map(\.label)).count == items.count,
                Set(items.map(\.value)).count == items.count, items.allSatisfy({ $0.value.count <= 80 })
            else { return false }
        case .pros: guard Set(items.map(\.label)) == ["Pro", "Con"] else { return false }
        case .release:
            guard items.allSatisfy({ ["Added", "Changed", "Fixed", "Removed"].contains($0.label) }) else {
                return false
            }
        case .chat: guard Set(items.map(\.label)).count == 2 else { return false }
        case .swimlane: guard Set(items.map(\.label)).count <= 6 && items.count <= 16 else { return false }
        case .org: guard items.count >= 2 else { return false }
        case .tabs: guard items.count <= 8 && Set(items.map(\.label)).count == items.count else { return false }
        case .shortcuts:
            guard items.allSatisfy({ $0.value.count <= 32 && $0.value.split(separator: " ").count <= 6 }) else {
                return false
            }
        case .palette:
            guard items.count <= 24, items.allSatisfy({ $0.value.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil }) else {
                return false
            }
        case .kanban: guard Set(items.map(\.label)).count <= 6 else { return false }
        case .quadrant: guard items.count == 4 else { return false }
        default: break
        }
        return RichIdentity.unique(items.map(\.id))
            && items.allSatisfy {
                !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.label.count <= 256
                    && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.value.utf8.count <= 8_192
            }
    }

    static func date(_ label: String) -> Date? {
        guard label.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return nil }
        let parts = label.split(separator: "-").compactMap { Int($0) }
        let cal = Calendar(identifier: .gregorian)
        let day = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        return day.isValidDate(in: cal) ? cal.date(from: day) : nil
    }

    var plainText: String { items.map { "\($0.label): \($0.value)" }.joined(separator: "\n") }
}

struct RichCalloutView: View {
    let callout: RichCallout

    var body: some View {
        DockCallout(
            tone: callout.tone == .warning ? .warning : callout.tone == .caution ? .danger : .info,
            icon: callout.tone.icon, title: callout.tone.rawValue.capitalized
        ) {
            MarkdownMessageView(markdown: callout.body).equatable()
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
    }
}

struct RichFactsView: View {
    let facts: RichFacts
    var inlineMarkdown = false
    @Environment(\.markdownOpenURL) private var openLink

    var body: some View {
        if let style = facts.style {
            RichTaskView(items: facts.items, style: style)
        } else {
            rows
        }
    }

    private var rows: some View {
        ViewThatFits(in: .horizontal) {
            Grid(
                alignment: .leadingFirstTextBaseline, horizontalSpacing: DockSpacing.page,
                verticalSpacing: DockSpacing.control
            ) {
                ForEach(facts.items) { item in
                    GridRow {
                        label(item)
                        value(item)
                    }
                    if item.id != facts.items.last?.id { rule }
                }
            }
            VStack(alignment: .leading, spacing: DockSpacing.control) {
                ForEach(facts.items) { item in
                    VStack(alignment: .leading, spacing: DockSpacing.micro) {
                        label(item)
                        value(item)
                    }
                    if item.id != facts.items.last?.id { rule }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .environment(\.openURL, openLink)
    }

    private func text(_ source: String) -> Text {
        inlineMarkdown
            ? Text(MarkdownMessageView.linkAffordances(in: MarkdownInlineParser.parse(source))) : Text(source)
    }

    private var rule: some View { Divider().overlay(Color.dockBorderLight).gridCellUnsizedAxes(.horizontal) }
    private func label(_ item: RichFacts.Item) -> some View {
        text(item.label).dockFont(.metadata, weight: .medium).foregroundStyle(Color.dockSecondaryText)
    }
    private func value(_ item: RichFacts.Item) -> some View {
        text(item.value).dockFont(.body, weight: .medium).foregroundStyle(Color.dockPrimaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}
