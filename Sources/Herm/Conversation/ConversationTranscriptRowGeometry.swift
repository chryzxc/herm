import SwiftUI

/// A transcript has one offered width and an unbounded reading height. Measuring
/// row flexibility at several heights makes TextKit and hosting views do extra work.
struct ConversationTranscriptStack: Layout {
    struct Cache {
        var width: CGFloat?
        var measuredSize: CGSize?
        var sizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        if cache.width == width, cache.sizes.count == subviews.count, let measured = cache.measuredSize {
            return measured
        }
        let rowProposal = ProposedViewSize(width: width, height: nil)
        cache.sizes = subviews.map { $0.sizeThatFits(rowProposal) }
        cache.width = width
        let size = CGSize(
            width: width ?? cache.sizes.map(\.width).max() ?? 0, height: cache.sizes.reduce(0) { $0 + $1.height })
        cache.measuredSize = size
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.width != bounds.width || cache.sizes.count != subviews.count {
            _ = sizeThatFits(proposal: .init(width: bounds.width, height: nil), subviews: subviews, cache: &cache)
        }
        var y = bounds.minY
        for (subview, size) in zip(subviews, cache.sizes) {
            subview.place(
                at: CGPoint(x: bounds.midX, y: y), anchor: .top, proposal: .init(width: bounds.width, height: nil))
            y += size.height
        }
    }

    // Nothing aligns to a row inside the transcript. The default asks every row for its guides.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? { nil }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout Cache
    ) -> CGFloat? { nil }
}

private enum ConversationRowCoordinateSpace: Hashable {
    case document
}

private struct ConversationRowFrames: PreferenceKey {
    static let defaultValue: [MessageNavigatorViewport] = []

    static func reduce(value: inout [MessageNavigatorViewport], nextValue: () -> [MessageNavigatorViewport]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    func conversationRowBounds(target: MessageNavigatorTarget, index: Int, contentRevision: Int) -> some View {
        background {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .named(ConversationRowCoordinateSpace.document))
                Color.clear.preference(
                    key: ConversationRowFrames.self,
                    value: [
                        .init(
                            target: target, index: index, minY: frame.minY, maxY: frame.maxY,
                            contentRevision: contentRevision)
                    ])
            }
        }
    }

    /// Pass resolved document-space coordinates through the preference graph.
    /// Changing the clip origin leaves them equal, so it cannot emit a new batch.
    func conversationRowGeometry<Measured: View>(
        @ViewBuilder measured: @escaping ([MessageNavigatorViewport]) -> Measured
    ) -> some View {
        coordinateSpace(name: ConversationRowCoordinateSpace.document)
            .backgroundPreferenceValue(ConversationRowFrames.self, measured)
    }
}
