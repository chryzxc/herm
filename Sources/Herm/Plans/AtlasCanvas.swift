import SwiftUI

struct AtlasCanvas: View {
    @Binding var board: ArtifactAtlas
    @Binding var pan: CGSize
    @GestureState private var panning = CGSize.zero
    @GestureState private var movement: (UUID, CGSize)?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.dockCanvas).contentShape(Rectangle())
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
                path.addLine(to: end)
            }.stroke(Color.dockSecondaryText, style: style)
            Image(systemName: "arrow.right.circle.fill")
                .rotationEffect(.radians(atan2(end.y - start.y, end.x - start.x)))
                .foregroundStyle(Color.dockPrimaryText)
                .background(Color.dockCanvas, in: Circle())
                .position(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func tile(_ card: ArtifactAtlas.Card) -> some View {
        let order = board.selection.firstIndex(of: card.id)
        return Button {
            if order == nil { board.selection.append(card.id) } else { board.selection.removeAll { $0 == card.id } }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(card.kind.rawValue)
                    if !card.group.isEmpty { Text(card.group).lineLimit(1) }
                    Spacer()
                    if card.pinned { Image(systemName: "pin.fill") }
                    if let order { Text("✓ \(order + 1)") }
                }.font(.caption).foregroundStyle(Color.dockSecondaryText)
                Text(card.title).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                Text(card.excerpt.isEmpty ? card.reference : card.excerpt)
                    .font(.system(size: 12)).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
            }
            .foregroundStyle(Color.dockPrimaryText)
            .frame(width: 192, height: 88, alignment: .topLeading)
            .dockCard(padding: 12, isActive: order != nil)
            .background(Color.dockCanvas, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.dockHover)
        .accessibilityAddTraits(order == nil ? [] : .isSelected)
        .accessibilityHint("Select in order to connect or compare. Drag to reposition.")
    }
}
