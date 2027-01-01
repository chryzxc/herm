import SwiftUI

struct RichTaskView: View {
    let items: [RichFacts.Item]
    let style: RichFacts.Style
    @Environment(\.richGlance) private var glance
    @State private var query = ""
    @State private var page = 0
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            switch style {
            case .habit, .shortlist, .order, .seating, .spelling, .packing, .status:
                RichOrganizerView(items: items, style: style)
            case .month, .week, .quiz, .match, .bilingual, .quote, .chat, .pros, .swimlane, .org,
                .breadcrumb, .release, .recipe, .contacts, .tabs:
                RichWorkspaceView(items: items, style: style)
            case .flashcards, .walkthrough:
                if glance {
                    ForEach(items) { item in entry(item) }
                } else {
                    deck
                }
            case .glossary:
                if !glance { DockSearchField(placeholder: "Find a term", text: $query) }
                let results = items.filter {
                    glance || query.isEmpty || $0.label.localizedStandardContains(query)
                        || $0.value.localizedStandardContains(query)
                }
                if results.isEmpty { Text("No matching terms").foregroundStyle(Color.dockSecondaryText) }
                ForEach(results) { item in entry(item) }
            case .agenda:
                Grid(
                    alignment: .leadingFirstTextBaseline, horizontalSpacing: DockSpacing.section,
                    verticalSpacing: DockSpacing.group
                ) {
                    ForEach(items) { item in
                        GridRow {
                            Text(item.label).dockFont(.metadata, weight: .medium).monospacedDigit()
                                .foregroundStyle(Color.dockSecondaryText)
                            HStack(alignment: .firstTextBaseline, spacing: DockSpacing.control) {
                                Circle().fill(Color.dockAccent).frame(width: 7, height: 7)
                                    .alignmentGuide(.firstTextBaseline) { $0.height + 1 }.accessibilityHidden(true)
                                Text(item.value).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            case .route: route
            case .shortcuts:
                ForEach(items) { item in
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text(item.label).fixedSize()
                            Spacer()
                            keys(item.value).fixedSize()
                        }
                        VStack(alignment: .leading) {
                            Text(item.label)
                            keys(item.value)
                        }
                    }
                }
            case .palette:
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 120), spacing: DockSpacing.control)],
                    spacing: DockSpacing.group
                ) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: DockSpacing.micro) {
                            DockThemeShape(cornerRadius: 8, role: .control)
                                .fill(Color(nsColor: NSColor(hex: item.value))).frame(height: 68)
                                .overlay {
                                    DockThemeShape(cornerRadius: 8, role: .control).stroke(Color.dockBorderLight)
                                }
                            Text(item.label).fontWeight(.medium)
                            Text(item.value).dockFont(.metadata, design: .monospaced).foregroundStyle(
                                Color.dockSecondaryText)
                        }.textSelection(.enabled).accessibilityElement(children: .combine)
                    }
                }
            case .kanban:
                let columns = items.reduce(into: [String]()) { if !$0.contains($1.label) { $0.append($1.label) } }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 165), spacing: DockSpacing.section, alignment: .topLeading)],
                    spacing: DockSpacing.section
                ) {
                    ForEach(columns, id: \.self) { name in
                        let tasks = items.filter { $0.label == name }
                        VStack(alignment: .leading, spacing: DockSpacing.control) {
                            HStack {
                                Text(name).fontWeight(.semibold)
                                Spacer()
                                Text("\(tasks.count)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            }
                            ForEach(tasks) { task in
                                Text(task.value).frame(maxWidth: .infinity, alignment: .leading)
                                    .dockPadding(DockSpacing.control).dockWell(.sunken).textSelection(.enabled)
                            }
                        }
                    }
                }
            case .quadrant:
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: 2)) {
                    ForEach(items) { item in
                        entry(item).frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
                            .dockPadding(DockSpacing.group).dockWell(.sunken)
                    }
                }
            case .revisions:
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: DockSpacing.tight) {
                        Label {
                            Text(item.label).strikethrough().foregroundStyle(Color.dockSecondaryText)
                        } icon: {
                            Text("−").foregroundStyle(Color.dockDestructive).accessibilityLabel("Before")
                        }
                        Label {
                            Text(item.value).fontWeight(.medium)
                        } icon: {
                            Text("+").foregroundStyle(Color.dockSuccess).accessibilityLabel("After")
                        }
                    }.textSelection(.enabled)
                    if item.id != items.last?.id { Divider() }
                }
            }
        }
        .onChange(of: items) { _, _ in
            page = 0
            revealed = false
            query = ""
        }
    }

    private func keys(_ value: String) -> some View {
        HStack(spacing: DockSpacing.micro) {
            ForEach(Array(value.split(separator: " ").enumerated()), id: \.offset) { _, key in
                Text(String(key)).dockFont(.body, weight: .medium).dockPadding(.vertical, DockSpacing.micro)
                    .dockPadding(.horizontal, DockSpacing.control).dockWell()
            }
        }.accessibilityElement(children: .ignore).accessibilityLabel(value)
    }

    private func entry(_ item: RichFacts.Item) -> some View {
        VStack(alignment: .leading, spacing: DockSpacing.micro) {
            Text(item.label).dockFont(.rowTitle, weight: .semibold)
            Text(item.value).foregroundStyle(Color.dockSecondaryText)
        }.fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    private var route: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HStack(alignment: .top, spacing: DockSpacing.group) {
                    VStack(spacing: DockSpacing.micro) {
                        Text("\(index + 1)").dockFont(.metadata, weight: .semibold).frame(width: 26, height: 26)
                            .background(Circle().fill(Color.dockAccent.opacity(0.12)))
                        if index < items.count - 1 { Rectangle().fill(Color.dockBorder).frame(width: 2) }
                    }
                    entry(item).dockPadding(.bottom, index < items.count - 1 ? DockSpacing.section : 0)
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var deck: some View {
        if items.indices.contains(page) {
            let item = items[page]
            let flash = style == .flashcards
            HStack {
                Text("\(flash ? "Card" : "Step") \(page + 1) of \(items.count)")
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).fixedSize()
                DockProgressBar(fraction: Double(page + 1) / Double(items.count))
            }
            Text(item.label).dockFont(.conversation, weight: .semibold).textSelection(.enabled)
            if !flash || revealed { Text(item.value).textSelection(.enabled) }
            if flash {
                Button(revealed ? "Hide answer" : "Show answer") { revealed.toggle() }.buttonStyle(.dockSecondary)
            }
            if items.count > 1 {
                HStack {
                    Button("Previous") {
                        page -= 1
                        revealed = false
                    }.disabled(page == 0)
                    Spacer()
                    Button(page + 1 == items.count ? "Start over" : "Next") {
                        page = (page + 1) % items.count
                        revealed = false
                    }
                }.buttonStyle(.dockSecondary)
            }
        }
    }
}
