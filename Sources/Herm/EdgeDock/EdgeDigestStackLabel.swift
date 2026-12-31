import SwiftUI

struct EdgeDigestStackLabel: View {
    let entry: HermNotice
    let item: EdgeDigestItem
    let gateway: String
    let count: Int
    let expanded: Bool
    let earlier: Bool
    let toggle: () -> Void
    let open: () -> Void
    let remove: () -> Void

    private var action: String {
        guard entry.canCheckCompletedSession else { return "Open source" }
        return entry.unavailable ? "Check reply" : "View reply"
    }

    private var scope: String {
        [gateway, entry.boardSlug, entry.source.rawValue].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            if earlier {
                Rectangle().fill(Color.dockBorderLight).frame(width: 1).padding(.horizontal, 8)
                    .accessibilityHidden(true)
            } else {
                Group {
                    if !item.enabled {
                        DockStatusIcon(state: .blocked)
                    } else if entry.kind == .completion {
                        DockStatusIcon(state: .complete)
                    } else {
                        DockIcon(entry.kind == .quota ? .gauge : .info, size: 14, color: .dockSecondaryText)
                    }
                }.frame(width: 17, height: 18).padding(.top, 7).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                let content = VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(earlier ? entry.kind.title : item.title)
                            .dockFont(.body)
                            .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        Text(timestamp).dockFont(.machineMetadata).monospacedDigit().fixedSize()
                            .foregroundStyle(Color.dockSecondaryText)
                    }
                    if !earlier || entry.unavailable {
                        Text(item.detail).dockFont(.metadata).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(item.enabled ? Color.dockSecondaryText : Color.dockWarning)
                    }
                    if !earlier {
                        Text(scope).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
                    }
                }
                .contentShape(Rectangle())
                Group {
                    if item.enabled {
                        Button(action: open) { content }.buttonStyle(.dockHover)
                    } else {
                        content.accessibilityElement(children: .combine)
                    }
                }
                .help("\(scope). \(item.summary)")
                .accessibilityLabel("\(scope). \(item.summary)")
                HStack(spacing: 6) {
                    if count > 1 {
                        Button(action: toggle) {
                            HStack(spacing: 4) {
                                DockIcon(expanded ? .caretDown : .caretRight, size: 10)
                                Text("\(count) updates").dockFont(.control).monospacedDigit()
                            }
                            .frame(minHeight: 24).contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        .accessibilityLabel("\(count) updates for \(item.title)")
                        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                        .accessibilityHint(expanded ? "Hide earlier updates" : "Show earlier updates")
                    }
                    Spacer(minLength: 0)
                    if item.enabled {
                        Button(action, action: open).buttonStyle(.dockLink)
                            .accessibilityLabel("\(action): \(item.title), \(scope), \(entry.createdAt.formatted())")
                    }
                    DockIconButton(
                        icon: .x, label: "Remove update from digest", hasBackground: false, size: 24, action: remove
                    )
                    .accessibilityLabel("Remove \(item.title) from digest, \(scope), \(entry.createdAt.formatted())")
                }
            }
            .dockPadding(.vertical, 6)
        }
        .dockFont(.metadata)
        .accessibilityElement(children: .contain)
    }

    private var timestamp: String {
        entry.createdAt.formatted(
            date: Calendar.current.isDateInToday(entry.createdAt) ? .omitted : .numeric, time: .shortened)
    }
}
