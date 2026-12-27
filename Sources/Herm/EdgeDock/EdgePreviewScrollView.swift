import SwiftUI

/// Replace the viewport's height with its content height, keeping the actual
/// toolbar, footer and insets (including the wide-camera toolbar fallback).
struct EdgePreviewHeight: PreferenceKey {
    struct Value: Equatable {
        var shell: CGFloat?
        var viewport: CGFloat?
        var content: CGFloat?

        var fitted: CGFloat? {
            guard let shell, let viewport, let content else { return nil }
            return ceil(shell - viewport + content)
        }
    }

    static var defaultValue: Value { Value() }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.shell = next.shell ?? value.shell
        value.viewport = next.viewport ?? value.viewport
        value.content = next.content ?? value.content
    }
}

struct EdgePreviewScrollView<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(spacing: 0) { content() }
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: EdgePreviewHeight.self, value: .init(content: geometry.size.height))
                    }
                }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .edgePreviewViewport()
    }
}

extension View {
    func edgePreviewViewport() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: EdgePreviewHeight.self, value: .init(viewport: geometry.size.height))
            }
        }
    }
}
