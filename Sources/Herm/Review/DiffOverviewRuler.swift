import SwiftUI

struct DiffOverviewRuler: View {
    let lines: [DiffLine]
    let notes: Set<Int>
    let jump: (Int) -> Void

    var body: some View {
        Canvas { context, size in
            let stride = size.height / CGFloat(max(1, lines.count))
            for (offset, line) in lines.enumerated() {
                let y = CGFloat(offset) * stride
                if line.kind == .addition || line.kind == .deletion {
                    let x: CGFloat = line.kind == .addition ? 1 : 6
                    let ink: Color = line.kind == .addition ? .dockSuccess : .dockDestructive
                    context.fill(Path(CGRect(x: x, y: y, width: 4, height: max(2, stride))), with: .color(ink))
                }
                if notes.contains(line.index) {
                    context.fill(Path(CGRect(x: 11, y: y, width: 5, height: max(3, stride))), with: .color(.dockAccent))
                }
            }
        }
        .frame(width: 18).contentShape(Rectangle())
        .overlay {
            GeometryReader { proxy in
                Color.clear.contentShape(Rectangle())
                    .accessibilityLabel("Change overview")
                    .accessibilityAction(named: "Jump to first change") {
                        if let line = lines.first(where: { $0.kind == .hunk }) { jump(line.index) }
                    }
                    .onTapGesture { point in
                        let offset = Int(point.y / max(1, proxy.size.height) * CGFloat(lines.count))
                        if let line = lines.prefix(max(0, offset + 1)).last(where: { $0.kind == .hunk })
                            ?? lines.first(where: { $0.kind == .hunk })
                        {
                            jump(line.index)
                        }
                    }
            }
        }
        .help("Additions, deletions and private notes. Click to jump to a change.")
        .accessibilityLabel("Change overview, \(notes.count) annotated lines")
    }
}
