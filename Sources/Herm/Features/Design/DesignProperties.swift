import SwiftUI

extension DesignNode.Kind {
    var title: String {
        switch self {
        case .board: "Artboard"
        case .ellipse: "Ellipse"
        case .rect: "Rectangle"
        case .text: "Text"
        }
    }
}

struct DesignDraft {
    var node: DesignNode
    let revision: Int
    let inserting: Bool

    func preview(in scene: DesignScene?) -> DesignNode? {
        revision == scene?.revision && node.valid ? node : nil
    }

    @MainActor
    static func new(_ kind: DesignNode.Kind, on board: DesignNode, revision: Int) -> Self {
        let width = max(1, (board.frame.width / 3).rounded())
        let height = max(1, (board.frame.height / 3).rounded())
        let text = kind == .text
        let ink =
            (board.fill.color.usingColorSpace(.sRGB)?.brightnessComponent ?? 1) > 0.55
            ? NSColor.black : NSColor.white
        let node = DesignNode(
            id: UUID().uuidString, kind: kind, board: board.id,
            x: width, y: height, width: text ? nil : width, height: text ? nil : height,
            text: text ? "New text" : nil, font: nil, fill: DockArtworkFill(ink),
            size: text ? min(512, max(4, (width / 5).rounded())) : nil, radius: nil, bold: nil)
        return Self(node: node, revision: revision, inserting: true)
    }
}

struct DesignProperties: View {
    @Binding var draft: DesignDraft
    @ObservedObject var workspace: DesignWorkspace
    let close: () -> Void

    private var changed: Bool { draft.revision != workspace.scene?.revision }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(draft.node.kind.title).dockFont(.body, weight: .semibold)
                Spacer()
                ColorPicker(
                    "Fill",
                    selection: Binding(
                        get: { Color(nsColor: draft.node.fill.color) },
                        set: { draft.node.fill = DockArtworkFill(NSColor($0)) }), supportsOpacity: false
                )
                .fixedSize()
            }
            if let text = Binding($draft.node.text) {
                TextField(draft.node.kind == .board ? "Artboard name" : "Text", text: text, axis: .vertical)
                    .lineLimit(1...5)
            }
            if draft.node.kind == .text {
                Picker(
                    "Typeface",
                    selection: Binding(
                        get: { draft.node.font ?? "sans-serif" },
                        set: { draft.node.font = $0 })
                ) {
                    Text("Sans serif").tag("sans-serif")
                    Text("Serif").tag("serif")
                    Text("Monospace").tag("monospace")
                }
                HStack {
                    number("Size", $draft.node.size, fallback: 32)
                    Toggle("Bold", isOn: Binding(get: { draft.node.bold ?? false }, set: { draft.node.bold = $0 }))
                }
            } else {
                HStack {
                    number("Width", $draft.node.width)
                    number("Height", $draft.node.height)
                }
                if draft.node.kind == .rect {
                    number("Corner radius", $draft.node.radius)
                }
            }
            if changed || !draft.node.valid {
                Text(
                    changed
                        ? "Design changed. Reopen this layer to edit the latest version."
                        : "Check the text and dimensions before saving."
                )
                .foregroundStyle(Color.dockSecondaryText).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", action: close).buttonStyle(.dockSecondary)
                Spacer()
                Button(draft.inserting ? "Add layer" : "Apply") {
                    workspace.commit(.layer(draft.node), at: draft.revision)
                    close()
                }.buttonStyle(.dockPrimary)
                    .disabled(!workspace.editable || changed || !draft.node.valid)
            }
        }
        .dockFont(.body)
        .dockButtonSize(.compact)
        .padding(14)
        .frame(width: 274)
    }

    private func number(_ title: String, _ value: Binding<CGFloat?>, fallback: CGFloat = 0) -> some View {
        HStack(spacing: 6) {
            Text(title).fixedSize()
            TextField(
                title,
                value: Binding<Double>(
                    get: { Double(value.wrappedValue ?? fallback) },
                    set: { value.wrappedValue = CGFloat($0) }), format: .number
            )
            .multilineTextAlignment(.trailing)
        }
    }
}
