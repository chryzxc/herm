import AppKit
import SwiftUI

/// Themed replacements for `.confirmationDialog`, `.alert` and `NSAlert`.
/// Actions are written the same way: plain `Button`s with roles. Each one runs, then closes the dialog.
extension View {
    /// Ask before a consequential action. A Cancel button is added when the actions have none.
    func dockConfirmation<Actions: View, Message: View>(
        _ title: String, isPresented: Binding<Bool>, @ViewBuilder actions: @escaping () -> Actions,
        @ViewBuilder message: @escaping () -> Message = { EmptyView() }
    ) -> some View {
        dockDialogSheet(isPresented) {
            DockDialog(title: title, fallback: "Cancel", actions: actions, message: message)
        }
    }

    /// `presenting` is read once when the dialog opens, so clearing it on dismissal never changes the closing text.
    func dockConfirmation<Value, Actions: View, Message: View>(
        _ title: String, isPresented: Binding<Bool>, presenting value: Value?,
        @ViewBuilder actions: @escaping (Value) -> Actions,
        @ViewBuilder message: @escaping (Value) -> Message
    ) -> some View {
        dockDialogSheet(isPresented) {
            DockPresentedDialog(title: title, value: value, actions: actions, message: message)
        }
    }

    func dockConfirmation<Value, Actions: View>(
        _ title: String, isPresented: Binding<Bool>, presenting value: Value?,
        @ViewBuilder actions: @escaping (Value) -> Actions
    ) -> some View {
        dockConfirmation(
            title, isPresented: isPresented, presenting: value, actions: actions, message: { _ in EmptyView() })
    }

    /// `dockConfirmation` for an alert that carries a value; the closing button comes from its actions.
    func dockAlert<Value, Actions: View, Message: View>(
        _ title: String, isPresented: Binding<Bool>, presenting value: Value?,
        @ViewBuilder actions: @escaping (Value) -> Actions,
        @ViewBuilder message: @escaping (Value) -> Message
    ) -> some View {
        dockConfirmation(title, isPresented: isPresented, presenting: value, actions: actions, message: message)
    }

    /// Report something that needs acknowledgement. An OK button is added when there are no actions.
    func dockAlert<Actions: View, Message: View>(
        _ title: String, isPresented: Binding<Bool>, @ViewBuilder actions: @escaping () -> Actions,
        @ViewBuilder message: @escaping () -> Message = { EmptyView() }
    ) -> some View {
        dockDialogSheet(isPresented) {
            DockDialog(title: title, fallback: "OK", actions: actions, message: message)
        }
    }

    /// Edit one title. Return saves it, and a blank title cannot be saved.
    func dockRename(
        _ heading: String, isPresented: Binding<Bool>, title: Binding<String>, save: @escaping () -> Void
    ) -> some View {
        dockDialogSheet(isPresented) { DockRenameDialog(heading: heading, title: title, save: save) }
    }

    /// A separate host keeps the dialog from competing with the view's own sheet.
    private func dockDialogSheet<Content: View>(
        _ isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        background { Color.clear.dockSheet(isPresented: isPresented, content: content) }
    }
}

private struct DockRenameDialog: View {
    let heading: String
    @Binding var title: String
    let save: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DockModal(title: heading, width: 400) {
            TextField("Title", text: $title).textFieldStyle(.dockGlass).focused($focused)
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(.dockSecondary).keyboardShortcut(.cancelAction)
            Button("Rename") {
                save()
                dismiss()
            }
            .buttonStyle(.dockPrimary).keyboardShortcut(.defaultAction)
            .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear { focused = true }
    }
}

private struct DockPresentedDialog<Value, Actions: View, Message: View>: View {
    let title: String
    @State var value: Value?
    let actions: (Value) -> Actions
    let message: (Value) -> Message

    var body: some View {
        DockDialog(title: title, fallback: "Cancel") {
            if let value { actions(value) }
        } message: {
            if let value { message(value) }
        }
    }
}

struct DockDialog<Actions: View, Message: View>: View {
    /// State keeps the opening title while the presenting value is cleared.
    @State private var title: String
    private let fallback: String
    private let confirmsOnReturn: Bool
    private let close: (() -> Void)?
    private let actions: () -> Actions
    private let message: () -> Message
    @State private var summary = DockDialogSummary()
    @State private var keys = DockDialogKeys()
    @Environment(\.dismiss) private var dismiss

    /// `fallback` titles the closing button added when the actions have none.
    /// `confirmsOnReturn: false` makes a security decision require a deliberate click.
    /// `close` replaces SwiftUI dismissal when AppKit hosts the dialog.
    init(
        title: String, fallback: String, confirmsOnReturn: Bool = true, close: (() -> Void)? = nil,
        @ViewBuilder actions: @escaping () -> Actions, @ViewBuilder message: @escaping () -> Message
    ) {
        _title = State(initialValue: title)
        self.fallback = fallback
        self.confirmsOnReturn = confirmsOnReturn
        self.close = close
        self.actions = actions
        self.message = message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DockSpacing.control) {
                Text(title).dockFont(.rowTitle, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                // A pasted log or draft scrolls, so the buttons always stay on screen.
                DockCappedHeight(maximum: 320) {
                    ViewThatFits(in: .vertical) {
                        messageText
                        ScrollView { messageText }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(20)
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            DockDialogActionLayout(spacing: DockLayout.controlGap) {
                actions().buttonStyle(style(reports: true))
                if needsFallback {
                    Button(fallback, role: .cancel) {}.buttonStyle(style(reports: false))
                }
            }
            .onPreferenceChange(DockDialogSummary.Key.self) { value in
                MainActor.assumeIsolated { summary = value }
            }
            .dockPadding(.horizontal, 20)
            .dockPadding(.vertical, 14)
            .dockPaneTint(Color.dockSurface.opacity(0.35))
        }
        .frame(width: 400)
        .background(DockPaneBackground())
        .dockThemedRoot()
        .background {
            Group {
                Button("", action: cancel).keyboardShortcut(.cancelAction)
                Button("", action: confirm).keyboardShortcut(.defaultAction)
            }
            .buttonStyle(.plain).focusable(false).focusEffectDisabled()
            .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var messageText: some View {
        message().dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cancel() {
        if let cancel = keys.cancel { cancel() } else { closeDialog() }
    }

    /// Return gives the only answer, or acknowledges a lone OK. It never chooses between answers.
    private func confirm() {
        if summary.choices == 0 { cancel() } else if summary.choices == 1, confirmsOnReturn { keys.confirm?() }
    }

    private var needsFallback: Bool {
        summary.cancels == 0 && (fallback == "Cancel" || summary.choices == 0)
    }

    private func closeDialog() {
        if let close { close() } else { dismiss() }
    }

    private func style(reports: Bool) -> DockDialogButtonStyle {
        DockDialogButtonStyle(
            choices: summary.choices, keys: reports ? keys : nil, close: closeDialog)
    }
}

/// How many answers the caller wrote, so one lone answer can be primary and a missing Cancel can be added.
private struct DockDialogSummary: Equatable, Sendable {
    var choices = 0
    var cancels = 0

    struct Key: PreferenceKey {
        static let defaultValue = DockDialogSummary()
        static func reduce(value: inout DockDialogSummary, nextValue: () -> DockDialogSummary) {
            let next = nextValue()
            value.choices += next.choices
            value.cancels += next.cancels
        }
    }
}

/// The answers Return and Escape give. SwiftUI ignores a `keyboardShortcut` set inside a
/// `PrimitiveButtonStyle`, so the dialog owns both keys and each button hands over its trigger.
@MainActor
private final class DockDialogKeys {
    var cancel: (() -> Void)?
    var confirm: (() -> Void)?
}

private struct DockDialogButtonStyle: PrimitiveButtonStyle {
    let choices: Int
    /// Nil for the fallback button, which is not one of the caller's answers.
    let keys: DockDialogKeys?
    let close: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        DockDialogButton(configuration: configuration, choices: choices, keys: keys, close: close)
    }
}

private struct DockDialogButton: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let choices: Int
    let keys: DockDialogKeys?
    let close: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    private func answer() {
        configuration.trigger()
        close()
    }

    /// Destructive answers are never on Return: losing data takes a deliberate click.
    private func register() {
        guard let keys else { return }
        let trigger: (() -> Void)? = isEnabled ? { answer() } : nil
        if configuration.role == .cancel {
            keys.cancel = trigger
        } else if configuration.role != .destructive {
            keys.confirm = trigger
        }
    }

    var body: some View {
        let _ = register()
        let cancels = configuration.role == .cancel
        let button = Button(role: configuration.role, action: answer) { configuration.label.lineLimit(1) }
        Group {
            if cancels {
                button.buttonStyle(DockModalButtonStyle(isPrimary: choices == 0))
            } else if configuration.role == .destructive {
                button.buttonStyle(.dockSecondary)
            } else {
                button.buttonStyle(DockModalButtonStyle(isPrimary: choices == 1))
            }
        }
        .preference(
            key: DockDialogSummary.Key.self,
            value: keys != nil ? DockDialogSummary(choices: cancels ? 0 : 1, cancels: cancels ? 1 : 0) : .init()
        )
        .layoutPriority(cancels ? -1 : 0)
    }
}

/// Right-aligned actions: the first answer sits at the trailing edge and Cancel leads the group.
/// Labels too long for one row stack at full width instead of truncating.
private struct DockDialogActionLayout: Layout {
    let spacing: CGFloat

    private func ordered(_ subviews: Subviews) -> [LayoutSubview] {
        subviews.filter { $0.priority >= 0 } + subviews.filter { $0.priority < 0 }
    }

    private func fits(_ sizes: [CGSize], width: CGFloat?) -> Bool {
        guard let width else { return true }
        return sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1)) <= width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let row = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
        let height =
            fits(sizes, width: proposal.width)
            ? sizes.map(\.height).max() ?? 0
            : sizes.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, sizes.count - 1))
        return CGSize(width: proposal.width ?? row, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let views = ordered(subviews)
        let sizes = views.map { $0.sizeThatFits(.unspecified) }
        if fits(sizes, width: bounds.width) {
            var x = bounds.maxX
            for (view, size) in zip(views, sizes) {
                view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(size))
                x -= size.width + spacing
            }
        } else {
            var y = bounds.minY
            for (view, size) in zip(views, sizes) {
                view.place(
                    at: CGPoint(x: bounds.maxX, y: y), anchor: .topTrailing,
                    proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                y += size.height + spacing
            }
        }
    }
}

/// Hosts a `DockDialog` for AppKit callers that have a window but no SwiftUI view to present from.
@MainActor
enum DockDialogWindow {
    static func make<Content: View>(_ content: Content) -> NSWindow {
        let host = NSHostingController(rootView: content)
        host.safeAreaRegions = []
        let window = NSPanel(
            contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
        return window
    }

    /// Attaches a yes/no question to `window`. Anything but the confirming button answers false.
    static func confirm(
        _ title: String, message: String, action: String, confirmsOnReturn: Bool, on window: NSWindow
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            var panel: NSWindow?
            var confirmed = false
            let dialog = DockDialog(
                title: title, fallback: "Cancel", confirmsOnReturn: confirmsOnReturn,
                close: { if let panel { window.endSheet(panel, returnCode: confirmed ? .OK : .cancel) } },
                actions: { Button(action) { confirmed = true } },
                message: { Text(message) })
            let sheet = make(dialog)
            panel = sheet
            window.beginSheet(sheet) { continuation.resume(returning: $0 == .OK) }
        }
    }
}

/// Takes its content's natural height up to `maximum`, then offers the content exactly that much.
private struct DockCappedHeight: Layout {
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: min(size.height, maximum))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
}
