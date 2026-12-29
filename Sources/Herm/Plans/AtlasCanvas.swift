import SwiftUI

struct AtlasCanvas: View {
    @Binding var board: ArtifactAtlas
    @Binding var pan: CGSize
    @GestureState private var panning = CGSize.zero
    @GestureState private var movement: (UUID, CGSize)?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    let x = (pan.width + panning.width).truncatingRemainder(dividingBy: 20)
                    let y = (pan.height + panning.height).truncatingRemainder(dividingBy: 20)
                    var dots = Path()
                    for column in stride(from: x, to: size.width, by: 20) {
                        for row in stride(from: y, to: size.height, by: 20) {
                            dots.addEllipse(in: CGRect(x: column, y: row, width: 1.6, height: 1.6))
                        }
                    }
                    context.fill(dots, with: .color(Color.dockSecondaryText.opacity(0.3)))
                }.background(Color.dockCanvas).contentShape(Rectangle())
                    .gesture(
                        DragGesture().updating($panning) { value, state, _ in state = value.translation }
                            .onEnded { value in
                                pan.width += value.translation.width
                                pan.height += value.translation.height
                            })
                ForEach(board.cards.filter { $0.kind == .region }) { region in
                    if let rect = board.regionBounds(region.id) {
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.dockSecondaryText, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .frame(width: rect.width, height: rect.height)
                            .position(
                                x: rect.midX + pan.width + panning.width, y: rect.midY + pan.height + panning.height
                            )
                            .allowsHitTesting(false).accessibilityLabel(region.title)
                    }
                }
                ForEach(board.edges) { edge in
                    if let start = board.card(edge.from), let end = board.card(edge.to) {
                        wire(edge, center(start), center(end))
                    }
                }
                ForEach(board.cards) { card in
                    tile(card)
                        .position(center(card))
                        .simultaneousGesture(move(card))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }

    private func center(_ card: ArtifactAtlas.Card) -> CGPoint {
        let delta = movement?.0 == card.id ? movement?.1 ?? .zero : .zero
        return CGPoint(
            x: card.center.x + pan.width + panning.width + delta.width,
            y: card.center.y + pan.height + panning.height + delta.height)
    }

    private func move(_ card: ArtifactAtlas.Card) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($movement) { value, state, _ in state = (card.id, value.translation) }
            .onEnded { value in
                guard let index = board.cards.firstIndex(where: { $0.id == card.id }) else { return }
                board.cards[index].center.x += value.translation.width
                board.cards[index].center.y += value.translation.height
            }
    }

    private func wire(_ edge: ArtifactAtlas.Edge, _ start: CGPoint, _ end: CGPoint) -> some View {
        let style = StrokeStyle(lineWidth: 1.5, dash: edge.relation.recorded ? [] : [5, 4])
        return Group {
            Path { path in
                path.move(to: start)
                let mid = (start.x + end.x) / 2
                path.addCurve(to: end, control1: CGPoint(x: mid, y: start.y), control2: CGPoint(x: mid, y: end.y))
            }.stroke(Color.dockSecondaryText, style: style)
            HStack(spacing: 3) {
                if abs(end.x - start.x) > 318 || abs(end.y - start.y) > 152 {
                    Text(edge.relation == .output ? "Output" : edge.relation.rawValue).font(.caption.weight(.medium))
                }
                Image(systemName: "arrow.right")
                    .rotationEffect(.radians(atan2(2 * (end.y - start.y), end.x - start.x)))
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

    private func tile(_ card: ArtifactAtlas.Card) -> some View {
        let order = board.selection.firstIndex(of: card.id)
        return Button {
            if order == nil { board.selection.append(card.id) } else { board.selection.removeAll { $0 == card.id } }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(card.kind.rawValue, systemImage: symbol(card.kind)).fontWeight(.medium)
                    if !card.group.isEmpty { Text(card.group).lineLimit(1) }
                    Spacer()
                    if card.pinned { Image(systemName: "pin.fill") }
                    if let order {
                        Text("\(order + 1)").fontWeight(.bold).foregroundStyle(Color.dockPrimaryText).frame(
                            width: 19, height: 19
                        ).background(Color.dockAccent.opacity(0.24), in: Circle())
                    }
                }.font(.caption).foregroundStyle(Color.dockSecondaryText)
                Text(card.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                Text(card.excerpt.isEmpty ? card.reference : card.excerpt)
                    .font(.system(size: 12)).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
            }
            .foregroundStyle(Color.dockPrimaryText)
            .frame(width: 192, height: 88, alignment: .topLeading)
            .dockCard(padding: 12, isActive: order != nil)
            .background(Color.dockCanvas, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(
                    order == nil ? Color.dockSecondaryText.opacity(0.38) : Color.dockAccent,
                    lineWidth: order == nil ? 1 : 2)
            }
        }
        .buttonStyle(.dockHover)
        .accessibilityAddTraits(order == nil ? [] : .isSelected)
        .accessibilityHint("Select in order to connect or compare. Drag to reposition.")
    }
}
