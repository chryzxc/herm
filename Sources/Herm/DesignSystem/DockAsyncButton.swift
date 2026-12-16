import SwiftUI

/// Presentation-only state; the action keeps ownership of errors and authoritative data.
@MainActor
final class DockAsyncAction: ObservableObject {
    @Published private(set) var isPending = false

    @discardableResult
    func perform(_ action: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
        guard !isPending else { return nil }
        isPending = true
        return Task { @MainActor in
            defer { isPending = false }
            await action()
        }
    }
}

/// For async controls that remain mounted while working. Confirmation/menu actions
/// must expose pending state on their persistent parent instead.
struct DockAsyncButton<Label: View>: View {
    let role: ButtonRole?
    let action: @MainActor () async -> Void
    let label: Label
    let showsProgressInPlace: Bool
    @Environment(\.dockActionSize) private var size
    @StateObject private var activity: DockAsyncAction

    init(
        role: ButtonRole? = nil, activity: DockAsyncAction = DockAsyncAction(), showsProgressInPlace: Bool = false,
        action: @escaping @MainActor () async -> Void,
        @ViewBuilder label: () -> Label
    ) {
        _activity = StateObject(wrappedValue: activity)
        self.role = role
        self.action = action
        self.label = label()
        self.showsProgressInPlace = showsProgressInPlace
    }

    var body: some View {
        Button(role: role) {
            activity.perform(action)
        } label: {
            if showsProgressInPlace || size == .inline {
                label.opacity(activity.isPending ? 0 : 1)
                    .overlay {
                        if activity.isPending { DockLoadingIndicator(size: 10).accessibilityHidden(true) }
                    }
            } else {
                HStack(spacing: 6) {
                    label
                    ZStack {
                        if activity.isPending { DockLoadingIndicator(size: 10) }
                    }
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                }
            }
        }
        .disabled(activity.isPending)
        .accessibilityValue(activity.isPending ? "In progress" : "")
    }
}

extension DockAsyncButton where Label == Text {
    init(
        _ title: String, role: ButtonRole? = nil, showsProgressInPlace: Bool = false,
        action: @escaping @MainActor () async -> Void
    ) {
        self.init(role: role, showsProgressInPlace: showsProgressInPlace, action: action) { Text(title) }
    }
}
