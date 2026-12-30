import SwiftUI

struct AtlasNavigation: View {
    let board: ArtifactAtlas
    let camera: AtlasCamera
    let area: CGRect
    let size: CGSize
    let navigate: (AtlasCamera?) -> Void
    let preview: (UUID) -> Void
    @State private var overview = false

    private var compact: Bool { size.width < 455 }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if compact && overview && size.height >= 360 { minimap }
            HStack(alignment: .bottom, spacing: 8) {
                DockFloatingToolbar {
                    DockIconButton(icon: .minus, label: "Zoom out") { zoom(0.8) }
                        .disabled(camera.scale <= 0.05)
                    if size.width >= 300 {
                        Button("\(Int((camera.scale * 100).rounded()))%") { zoom(1 / camera.scale) }
                            .buttonStyle(.dockLink).monospacedDigit().dockToolInset()
                            .accessibilityHint("Reset to actual size")
                    }
                    DockIconButton(icon: .plus, label: "Zoom in") { zoom(1.25) }
                        .disabled(camera.scale >= 4)
                    DockToolDivider()
                    DockIconButton(icon: .arrowsOutSimple, label: "Fit all cards") { navigate(nil) }
                    DockIconButton(icon: .crosshair, label: "Center selection") {
                        navigate(AtlasCamera.fit(board.selected.reduce(CGRect.null) { $0.union($1.frame) }, in: area))
                    }.disabled(board.selection.isEmpty)
                    if size.height >= 360 || !compact {
                        DockIconButton(icon: .mapTrifold, label: "Show overview", isOn: overview) {
                            overview.toggle()
                        }
                    }
                    if let id = board.selection.last {
                        DockIconButton(icon: .notePencil, label: "Preview and annotate") { preview(id) }
                    }
                }
                Spacer(minLength: 0)
                if !compact && overview { minimap }
            }
        }
        .font(.system(size: 12))
        .padding(12)
    }

    private func zoom(_ factor: CGFloat) {
        navigate(camera.zoomed(by: factor, at: CGPoint(x: area.midX, y: area.midY), in: area))
    }

    private var minimap: some View {
        let inset = CGRect(x: 7, y: 7, width: 120, height: 72)
        let map = AtlasCamera.fit(board.bounds, in: inset, limit: 1)
        let visible = CGRect(
            origin: camera.world(.zero, in: area),
            size: CGSize(width: size.width / camera.scale, height: size.height / camera.scale))
        return Canvas { context, _ in
            let window = map.screen(visible, in: inset).intersection(inset)
            if !window.isEmpty {
                context.fill(Path(window), with: .color(Color.dockAccent.opacity(0.09)))
                context.stroke(Path(window), with: .color(Color.dockAccent), lineWidth: 1)
            }
            for card in board.cards {
                let rect = map.screen(card.frame, in: inset)
                let mark = rect.insetBy(dx: min(1, rect.width / 4), dy: min(1, rect.height / 4))
                let ink = board.selection.contains(card.id) ? Color.dockAccent : Color.dockSecondaryText
                context.fill(Path(roundedRect: mark, cornerRadius: 2), with: .color(ink))
            }
        }
        .frame(width: 134, height: 86).dockHUDPanel().contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { value in
                navigate(AtlasCamera(center: map.world(value.location, in: inset), scale: camera.scale))
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Map overview, \(board.cards.count) cards")
        .accessibilityAction(named: "Fit all cards") { navigate(nil) }
        .help("Click or drag to navigate")
    }
}

struct AtlasEmpty: View {
    let hasChats: Bool
    let add: () -> Void
    let shelf: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right")
                Image(systemName: "arrow.triangle.branch").rotationEffect(.degrees(90))
                    .foregroundStyle(Color.dockAccent)
                VStack(spacing: 10) {
                    Image(systemName: "text.bubble")
                    Image(systemName: "doc.richtext")
                }
            }.font(.system(size: 22, weight: .light)).accessibilityHidden(true)
            Text("Start a conversation map").fontWeight(.semibold)
            Text(
                hasChats
                    ? "Add chats or choose an output to trace its source."
                    : "Choose an output or add a question in the inspector."
            )
            .foregroundStyle(Color.dockSecondaryText).multilineTextAlignment(.center)
            .frame(maxWidth: 240).fixedSize(horizontal: false, vertical: true)
            HStack {
                if hasChats { Button("Add recent chats", action: add).buttonStyle(.dockPrimary) }
                Button("Open Shelf", action: shelf).buttonStyle(.dockSecondary)
            }
        }.font(.system(size: 12)).foregroundStyle(Color.dockPrimaryText).padding(12)
    }
}

struct AtlasAnnotation: View {
    @Binding var board: ArtifactAtlas
    let card: ArtifactAtlas.Card

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(card.kind == .region ? "Region note" : "Annotation", systemImage: "square.and.pencil")
                .font(.system(size: 12, weight: .semibold))
            TextField(
                "Write a temporary note",
                text: Binding(
                    get: { board.card(card.id)?.note ?? "" },
                    set: { board.updateAnnotation($0, for: card.id) }), axis: .vertical
            )
            .textFieldStyle(.dockGlass).lineLimit(2...6).id(card.id)
            .accessibilityLabel("Annotation for \(card.title)")
        }
    }
}
