import SwiftUI

struct AtlasCanvas<Thumbnail: View>: View {
    @Binding var board: ArtifactAtlas
    @Binding var camera: AtlasCamera?
    let hasChats: Bool
    let add: () -> Void
    let shelf: () -> Void
    let preview: (UUID) -> Void
    @ViewBuilder let thumbnail: (UUID) -> Thumbnail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: UUID?
    @GestureState private var panning = CGSize.zero
    @GestureState private var movement: (UUID, CGSize)?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let bottom: CGFloat = size.width >= 455 ? 116 : (size.height >= 360 ? 156 : 66)
            let area = CGRect(x: 14, y: 14, width: max(1, size.width - 28), height: max(1, size.height - bottom - 14))
            let base = camera ?? AtlasCamera.fit(board.bounds, in: area)
            let view = base.panned(panning)
            let origin = view.screen(CGPoint.zero, in: area)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    let step = SpecMapGrid.screenSpacing(zoom: view.scale)
                    let x = SpecMapGrid.offset(for: origin.x, spacing: step)
                    let y = SpecMapGrid.offset(for: origin.y, spacing: step)
                    var dots = Path()
                    for column in stride(from: x, to: size.width, by: step) {
                        for row in stride(from: y, to: size.height, by: step) {
                            dots.addEllipse(in: CGRect(x: column, y: row, width: 1.6, height: 1.6))
                        }
                    }
                    context.fill(dots, with: .color(Color.dockBorder))
                }.background(Color.dockCanvas).contentShape(Rectangle())
                    .dockTapAction { board.selection = [] }
                    .gesture(
                        DragGesture().updating($panning) { value, state, _ in state = value.translation }
                            .onEnded { camera = base.panned($0.translation) })
                if board.cards.isEmpty {
                    AtlasEmpty(hasChats: hasChats, add: add, shelf: shelf)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    content(projected(view.scale), camera: view)
                        .frame(width: size.width, height: size.height, alignment: .topLeading)
                        .scaleEffect(view.scale, anchor: .topLeading)
                        .offset(x: origin.x, y: origin.y)
                    SpecMapZoomInput { factor, anchor in
                        camera = (camera ?? base).zoomed(by: factor, at: anchor, in: area)
                    }.allowsHitTesting(false)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                if !board.cards.isEmpty {
                    AtlasNavigation(
                        board: board, camera: view, area: area, size: size,
                        navigate: { camera = $0 }, preview: preview)
                }
            }
            .onChange(of: focused) { _, id in
                guard let id, let card = board.card(id) else { return }
                if view.scale < 0.65 || !area.contains(view.screen(card.frame, in: area)) {
                    camera = AtlasCamera(center: card.center)
                }
            }
        }
    }

    private func content(_ scene: ArtifactAtlas, camera: AtlasCamera) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(scene.cards.filter { $0.kind == .region }) { region in
                if let rect = scene.regionBounds(region.id) {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.dockSecondaryText, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false).accessibilityLabel(region.title)
                }
            }
            ForEach(scene.edges) { edge in
                if let start = scene.card(edge.from), let end = scene.card(edge.to) {
                    wire(edge, start.center, end.center, detailed: camera.scale >= 0.6)
                }
            }
            ForEach(scene.cards) { card in
                let dragging = movement?.0 == card.id
                tile(card, view: camera)
                    .scaleEffect(dragging && !reduceMotion ? 1.04 : 1)
                    .animation(reduceMotion ? nil : .dockEase(duration: 0.16), value: dragging)
                    .simultaneousGesture(move(card, camera: camera))
                    .position(card.center)
                    .zIndex(dragging ? 3 : board.selection.last == card.id ? 2 : 1)
            }
        }
    }

    private func projected(_ scale: CGFloat) -> ArtifactAtlas {
        guard let (id, delta) = movement else { return board }
        var scene = board
        scene.move(id, by: delta, scale: scale)
        return scene
    }

    private func move(_ card: ArtifactAtlas.Card, camera: AtlasCamera) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($movement) { value, state, _ in state = (card.id, value.translation) }
            .onEnded { value in
                self.camera = camera
                board.move(card.id, by: value.translation, scale: camera.scale)
            }
    }

    private func wire(_ edge: ArtifactAtlas.Edge, _ start: CGPoint, _ end: CGPoint, detailed: Bool) -> some View {
        let active = board.selection.last == edge.from || board.selection.last == edge.to
        let style = StrokeStyle(lineWidth: active ? 2.5 : 1.5, dash: edge.relation.recorded ? [] : [5, 4])
        let horizontal = abs(end.x - start.x) > 238
        let dx: CGFloat = horizontal ? (end.x > start.x ? 108 : -108) : 0
        let dy: CGFloat = horizontal ? 0 : (end.y > start.y ? 56 : -56)
        let a = CGPoint(x: start.x + dx, y: start.y + dy)
        let b = CGPoint(x: end.x - dx, y: end.y - dy)
        return Group {
            Path { path in
                path.move(to: a)
                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                path.addCurve(
                    to: b, control1: horizontal ? CGPoint(x: mid.x, y: a.y) : CGPoint(x: a.x, y: mid.y),
                    control2: horizontal ? CGPoint(x: mid.x, y: b.y) : CGPoint(x: b.x, y: mid.y))
            }.stroke(active ? Color.dockAccent : Color.dockSecondaryText, style: style)
            HStack(spacing: 3) {
                if detailed && (abs(end.x - start.x) > 318 || abs(end.y - start.y) > 152) {
                    Text(edge.relation == .output ? "Output" : edge.relation.rawValue).font(.caption.weight(.medium))
                }
                Image(systemName: "arrow.right")
                    .rotationEffect(
                        .radians(atan2((b.y - a.y) * (horizontal ? 2 : 1), (b.x - a.x) * (horizontal ? 1 : 2))))
            }.padding(4)
                .foregroundStyle(Color.dockPrimaryText)
                .background(Color.dockCanvas, in: Capsule())
                .position(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func symbol(_ kind: ArtifactAtlas.Kind) -> String {
        switch kind {
        case .chat: "bubble.left.and.bubble.right"
        case .output: "doc.richtext"
        case .answer: "text.bubble"
        case .question: "questionmark.bubble"
        case .finding: "lightbulb"
        case .quote: "quote.opening"
        case .source: "link"
        case .region: "rectangle.dashed"
        }
    }

    private func contents(_ card: ArtifactAtlas.Card, order: Int?, scale: CGFloat) -> some View {
        let ink = order == nil ? Color.dockSecondaryText.opacity(0.38) : Color.dockAccent
        let compact = scale < 0.65
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if compact {
                    Image(systemName: symbol(card.kind)).font(.system(size: 24))
                } else {
                    Label(card.kind.rawValue, systemImage: symbol(card.kind)).fontWeight(.medium)
                }
                if !card.group.isEmpty { Text(card.group).lineLimit(1) }
                Spacer()
                if card.pinned { Image(systemName: "pin.fill") }
                if let order {
                    Text("\(order + 1)").fontWeight(.bold).foregroundStyle(Color.dockPrimaryText).frame(
                        width: 19, height: 19
                    ).background(Color.dockAccent.opacity(0.24), in: Circle())
                }
            }.font(.caption).foregroundStyle(Color.dockSecondaryText)
            HStack(alignment: .top, spacing: 8) {
                if card.kind == .output && !compact {
                    thumbnail(card.id).frame(width: 66, height: 60).clipped()
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.title.isEmpty ? card.kind.rawValue : card.title)
                        .font(.system(size: compact ? 25 : 13, weight: .semibold)).lineLimit(2)
                    if !compact {
                        if !card.annotation.isEmpty {
                            Label(card.annotation, systemImage: "square.and.pencil").lineLimit(2)
                        } else {
                            Text(card.excerpt.isEmpty ? card.reference : String(card.excerpt.prefix(220)))
                                .foregroundStyle(Color.dockSecondaryText).lineLimit(3)
                        }
                    }
                }.font(.system(size: 12))
            }
        }
        .foregroundStyle(Color.dockPrimaryText)
        .frame(width: 192, height: 88, alignment: .topLeading)
        .dockCard(padding: 12, isActive: order != nil)
        .background(Color.dockCanvas, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    focused == card.id ? Color.dockPrimaryText : ink,
                    lineWidth: focused == card.id ? 3 : (order == nil ? 1 : 2))
        }
    }

    private func tile(_ card: ArtifactAtlas.Card, view: AtlasCamera) -> some View {
        let order = board.selectionOrder[card.id]
        return Button {
            if order == nil { board.selection.append(card.id) } else { board.selection.removeAll { $0 == card.id } }
        } label: {
            contents(card, order: order, scale: view.scale)
        }
        .buttonStyle(.dockHover)
        .focused($focused, equals: card.id)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            guard board.card(card.id) != nil else { return }
            camera = view
            let step: CGSize =
                switch direction {
                case .up: CGSize(width: 0, height: -12)
                case .down: CGSize(width: 0, height: 12)
                case .left: CGSize(width: -12, height: 0)
                case .right: CGSize(width: 12, height: 0)
                default: .zero
                }
            board.move(card.id, by: step, scale: 1)
        }
        .onKeyPress(.return) {
            preview(card.id)
            return .handled
        }
        .dockContextMenu { Button("Preview and annotate") { preview(card.id) } }
        .accessibilityAction(named: "Preview and annotate") { preview(card.id) }
        .accessibilityValue(order.map { "Selection \($0 + 1)" } ?? "Not selected")
        .accessibilityAddTraits(order == nil ? [] : .isSelected)
        .accessibilityHint("Select in order to connect or compare. Arrow keys move. Return previews and annotates.")
    }
}
