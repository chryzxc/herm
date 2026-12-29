import SwiftUI

struct NavigatorCommandBrowser: View {
    let rows: [NavigatorCommand]
    let current: NavigatorCommand?
    let hover: (String) -> Void
    let commit: (NavigatorCommand) -> Void
    let clear: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 570
            let layout = compact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            if let current {
                layout {
                    results(current)
                    Divider()
                    preview(current, compact: compact)
                        .frame(width: compact ? nil : geometry.size.width * 0.42, height: compact ? 126 : nil)
                        .background(Color.dockSurface4)
                }
            } else {
                NavigatorEmpty(title: "No matching work or actions", actionTitle: "Clear search", action: clear)
            }
        }
    }

    private func results(_ current: NavigatorCommand) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rows) { row in
                        let active = row.id == current.id
                        Button {
                            commit(row)
                        } label: {
                            HStack(spacing: 10) {
                                DockIcon(row.icon).frame(width: 18)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.title).font(.system(size: 12, weight: .medium))
                                    Text(row.detail).font(.system(size: 11)).foregroundStyle(Color.dockSecondaryText)
                                }.lineLimit(1)
                                Spacer(minLength: 2)
                                if row.enabled, let shortcut = row.shortcut {
                                    Text(shortcut.keycap).font(.system(size: 12)).fixedSize()
                                } else if active {
                                    DockIcon(row.enabled ? .caretRight : .lock, size: 12)
                                }
                            }
                            .foregroundStyle(row.enabled ? Color.dockPrimaryText : Color.dockMetadataText)
                            .dockListRow(isHighlighted: active).contentShape(Rectangle())
                        }
                        .buttonStyle(.dockPress).disabled(!row.enabled)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .onHover { if $0 { hover(row.id) } }
                        .id(row.id)
                    }
                }.padding(6)
            }
            .onChange(of: current.id, initial: true) { proxy.scrollTo(current.id) }
        }
    }

    private func preview(_ row: NavigatorCommand, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                DockIcon(row.icon).foregroundStyle(Color.dockAccent)
                Text(row.category).foregroundStyle(Color.dockSecondaryText)
                Spacer()
                if row.enabled, let shortcut = row.shortcut { Text(shortcut.keycap) }
            }.font(.system(size: 12, weight: .medium))
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(row.title).font(.system(size: 14, weight: .semibold)).lineLimit(compact ? 1 : 3)
                    Text(row.detail).font(.system(size: 12)).foregroundStyle(Color.dockSecondaryText)
                        .lineLimit(compact ? 2 : 5)
                }
                if compact, let live = row.live {
                    Spacer(minLength: 0)
                    live.frame(width: 160, height: 70).scaleEffect(0.55).frame(width: 90, height: 40).id(row.id)
                }
            }
            if !compact, let live = row.live {
                live.frame(height: 70).padding(14).dockWell(.sunken)
                    .id(row.id)
            }
            Spacer(minLength: 0)
            if row.enabled {
                Button(row.category == "Open" ? "Open  ↩" : "Run  ↩") { commit(row) }
                    .buttonStyle(.dockPrimary).keyboardShortcut(row.shortcut?.shortcut)
                    .accessibilityLabel(row.title)
            } else {
                DockIconLabel("Unavailable", icon: .lock).font(.system(size: 12))
            }
        }
        .foregroundStyle(Color.dockPrimaryText)
        .padding(compact ? 10 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: row.id)
    }
}
