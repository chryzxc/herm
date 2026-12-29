import Combine
import SwiftUI

/// Reuse the transcript's native reader phase. A scroller moving without a
/// live-scroll notification would otherwise keep hit-testing every passing row.
struct ConversationScrollHitTesting: ViewModifier {
    let controller: ConversationScrollController
    @State private var isScrolling = false

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!isScrolling)
            // Bounds notifications can arrive during layout. Only commit the
            // two phase changes, and apply them outside that layout pass.
            .onReceive(controller.userScrollPhase.receive(on: DispatchQueue.main)) { isScrolling = $0 }
    }
}

struct ConversationLatestMessageControl: View {
    let presentation: ConversationScrollPresentationState
    var isWorking = false
    let onSelect: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if presentation.showsLatestControl {
                let unread = presentation.unseenMessageCount
                Button(action: onSelect) {
                    HStack(spacing: 7) {
                        Group {
                            if isWorking {
                                DockLayerMotion(kind: .fallingArrow(period: 1.8), color: .dockAccent)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            } else {
                                DockIcon(.arrowDown, size: 11, color: Color.dockPrimaryText)
                            }
                        }
                        .frame(width: 22, height: 22)
                        if unread > 0 {
                            Text("\(unread) new \(unread == 1 ? "message" : "messages")")
                                .dockFont(.body, weight: .semibold)
                                .monospacedDigit()
                                .contentTransition(.numericText(value: Double(unread)))
                                .transition(DockMotion.reveal(from: .leading, reduceMotion: reduceMotion))
                        }
                    }
                    .foregroundStyle(Color.dockPrimaryText)
                    .dockPadding(.horizontal, unread > 0 ? 14 : 0)
                    .frame(minWidth: 34, minHeight: 34)
                    .background(
                        Capsule()
                            .fill(Color.dockOpaqueCanvas)
                            .overlay(Capsule().fill(Color.dockControlSurface))
                            .overlay(Capsule().stroke(Color.dockBorder, lineWidth: DockLayout.outline))
                    )
                    .animation(DockMotion.animation(reduceMotion: reduceMotion), value: unread)
                }
                .buttonStyle(.dockHover)
                .help("Scroll to bottom")
                .accessibilityLabel(unread > 0 ? "Scroll to bottom, \(unread) new" : "Scroll to bottom")
                .accessibilityValue(isWorking ? "Response in progress" : "")
                .transition(
                    .opacity.combined(with: .scale(scale: 0.94, anchor: .bottom))
                        .combined(with: .offset(y: DockMotion.revealDistance))
                )
                .dockPadding(.bottom, 12)
            }
        }
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: presentation.showsLatestControl)
    }
}

struct ConversationScrollNavigator: View {
    let presentation: ConversationScrollPresentationState
    let snapshot: MessageNavigatorSnapshot
    let sessionID: String
    @Binding var isSearchPresented: Bool
    let showsMap: Bool
    let isLoadingHistory: Bool
    let searchHistory: (MessageNavigatorSearchRequest) async throws -> [MessageNavigatorItem]
    var reviewHistory: (() -> Void)?
    let onSelect: (MessageNavigatorItem) -> Void

    var body: some View {
        MessageNavigatorView(
            snapshot: snapshot,
            sessionID: sessionID,
            visibleTargets: presentation.visibleTargets,
            isSearchPresented: $isSearchPresented,
            showsMap: showsMap,
            isLoadingHistory: isLoadingHistory,
            searchHistory: searchHistory,
            reviewHistory: reviewHistory,
            onSelect: onSelect
        )
    }
}
