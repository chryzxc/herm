import SwiftUI

struct DiffOverviewRuler: View {
    let document: DiffDocument
    let notes: Set<Int>
    var target: Int? = nil
    let jump: (Int) -> Void
    @State private var hover: Int?
    @GestureState private var drag: Int?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let map = document.hunkMap
        let current = map.containing(target)
        let preview = map.containing(drag ?? hover)
        GeometryReader { proxy in
            let height = max(1, proxy.size.height)
            let row = height / CGFloat(max(1, document.lines.count))
            ZStack(alignment: .topLeading) {
                DiffRulerMarks(lines: document.lines, notes: notes).overlay(alignment: .topLeading) {
                    if let active = preview ?? current ?? (focused ? map.hunks.first : nil) {
                        let y = CGFloat(active.rows.lowerBound) * row
                        Rectangle().fill(Color.dockAccent.opacity(drag == nil ? 0.12 : 0.22))
                            .overlay(alignment: .leading) { Color.dockAccent.frame(width: focused ? 4 : 2) }
                            .frame(height: max(3, CGFloat(active.rows.count) * row)).offset(y: y)
                            .animation(reduced || preview != nil ? nil : .dockEase(duration: 0.16), value: active.id)
                        if preview != nil {
                            Text("\(active.number) / \(map.hunks.count)   +\(active.added)  −\(active.removed)")
                                .font(.caption).monospacedDigit().foregroundStyle(Color.dockPrimaryText)
                                .padding(6).background(Color.dockCanvas).dockWell(radius: 6, stroke: .dockBorder)
                                .fixedSize().alignmentGuide(.leading) { $0.width + 4 }
                                .offset(y: min(y, max(0, height - 28))).allowsHitTesting(false)
                        }
                    }
                }
            }
            .frame(width: proxy.size.width, height: height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase {
                    hover = map.at(fraction: point.y / height)?.id
                } else {
                    hover = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($drag) { value, state, _ in state = map.at(fraction: value.location.y / height)?.id }
                    .onEnded { value in
                        if let hit = map.at(fraction: value.location.y / height) { jump(hit.id) }
                    })
        }
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { key in
            guard !map.hunks.isEmpty else { return .ignored }
            let delta = key.key == .downArrow ? 1 : key.key == .upArrow ? -1 : 0
            let start = current.map { $0.number - 1 } ?? (delta < 0 ? map.hunks.count : -1)
            jump(map.hunks[min(map.hunks.count - 1, max(0, start + delta))].id)
            return .handled
        }
        .help("Drag to preview changes. Release to jump. Use Up and Down to navigate.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Change overview, \(notes.count) annotated lines")
        .accessibilityValue(current?.label ?? "\(map.hunks.count) changes")
        .accessibilityActions {
            ForEach(map.hunks) { hunk in Button(hunk.label) { jump(hunk.id) } }
        }
    }
}

/// Pointer and keyboard previews only change the overlay above this drawing.
private struct DiffRulerMarks: View {
    let lines: [DiffLine]
    let notes: Set<Int>

    var body: some View {
        Canvas { context, size in
            let row = size.height / CGFloat(max(1, lines.count))
            let lane = (size.width - 10) / 2
            for (offset, line) in lines.enumerated() {
                let y = CGFloat(offset) * row
                let width = max(3, lane * min(1, CGFloat(line.text.utf16.count) / 48))
                let added = line.kind == .addition
                let changed = added || line.kind == .deletion
                let ink: Color = added ? .dockSuccess : .dockDestructive
                let bar = CGRect(
                    x: added ? 5 + lane : 4, y: y, width: changed ? width : width * 2,
                    height: max(1, min(6, row * 0.8)))
                context.fill(Path(bar), with: .color(changed ? ink : .dockBorder))
                if notes.contains(line.index) {
                    let mark = CGRect(x: size.width - 4, y: y, width: 4, height: max(3, row))
                    context.fill(Path(mark), with: .color(.dockAccent))
                }
            }
        }.background(Color.dockBorderLight.opacity(0.25))
    }
}
