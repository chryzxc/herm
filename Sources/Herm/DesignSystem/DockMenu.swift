import SwiftUI

/// A themed replacement for SwiftUI's `Menu`. The native menu is drawn by
/// AppKit with system colors and can ignore the selected Dock theme, so this
/// presents the same content in a popover painted with theme tokens.
///
/// Content is written like a `Menu`: `Button`s become rows and dismiss the
/// popover, `Toggle`s become checkable rows, nested `DockMenu`s open a
/// submenu, and `DockMenuSection` / `DockMenuOption` cover section headers
/// and picker-style choices.
struct DockMenu<Label: View, Content: View>: View {
    private let content: Content
    private let label: Label
    private let outlined: Bool
    private let primary: Bool
    private let tile: Bool
    private let anchor: PopoverAttachmentAnchor
    @State private var isOpen = false
    @State private var isHovered = false
    @Environment(\.dockMenuDepth) private var depth
    @Environment(\.dockMenuDismiss) private var dismissParent
    @Environment(\.isEnabled) private var isEnabled

    /// `anchor` pins where the popover attaches; a label whose width changes should pass a fixed edge so the popover stays put.
    /// `tile` draws a card at the root or a grid cell without a disclosure caret in a submenu.
    init(
        outlined: Bool = false, primary: Bool = false, tile: Bool = false,
        anchor: PopoverAttachmentAnchor = .rect(.bounds),
        @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label
    ) {
        self.outlined = outlined
        self.primary = primary
        self.tile = tile
        self.anchor = anchor
        self.content = content()
        self.label = label()
    }

    var body: some View {
        trigger
            .opacity(isEnabled ? 1 : 0.4)
            .dockPopover(isPresented: $isOpen, attachmentAnchor: anchor, arrowEdge: depth > 0 ? .trailing : .bottom) {
                DockMenuPanel(content: content)
                    .environment(\.dockMenuDepth, depth + 1)
                    .environment(
                        \.dockMenuDismiss,
                        {
                            isOpen = false
                            dismissParent()
                        })
            }
    }

    @ViewBuilder
    private var trigger: some View {
        if depth > 0, tile {
            DockMenuRowChrome(isHovered: (isHovered || isOpen) && isEnabled, tint: nil) { label }
                .onHover { isHovered = $0 }
                .onTapGesture { if isEnabled { isOpen.toggle() } }
                .accessibilityAddTraits(.isButton)
        } else if depth > 0 {
            Button {
                isOpen.toggle()
            } label: {
                DockMenuRowChrome(isHovered: (isHovered || isOpen) && isEnabled, tint: nil) {
                    HStack(spacing: 8) {
                        label
                        Spacer(minLength: 12)
                        DockIcon(.caretRight, size: 10, color: Color.dockMetadataText)
                    }
                }
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
        } else if primary {
            actionButton.buttonStyle(.dockPrimary)
        } else if outlined {
            actionButton.buttonStyle(.dockSecondary)
        } else if tile {
            actionButton.buttonStyle(DockCardButtonStyle())
        } else {
            actionButton.buttonStyle(.dockHover)
        }
    }

    private var actionButton: some View {
        Button {
            isOpen.toggle()
        } label: {
            label.contentShape(Rectangle())
        }
    }
}

extension DockMenu where Label == Text {
    init(_ title: some StringProtocol, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(title) }
    }
}

extension DockMenu where Label == SwiftUI.Label<Text, Image> {
    init(_ title: some StringProtocol, icon: Ph, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label(title, icon: icon) }
    }
}

/// A menu button's title and caret, so an outlined menu never reads as a plain action.
struct DockMenuLabel: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        HStack(spacing: DockSpacing.tight) {
            Text(title).lineLimit(1)
            DockIcon(.caretDown, size: 11, color: Color.dockMetadataText)
        }
    }
}

/// A section header inside a `DockMenu`.
struct DockMenuSection<Content: View>: View {
    let title: String
    let leading: AnyView?
    let content: Content

    init(_ title: String, leading: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.leading = leading
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                leading
                Text(title)
            }
            .dockFont(.compactStatus, weight: .semibold)
            .foregroundStyle(Color.dockMetadataText)
            .dockPadding(.horizontal, 8)
            .dockPadding(.top, 6)
            .dockPadding(.bottom, 2)
            content
        }
    }
}

/// A checkable choice inside a `DockMenu` that is not tied to a `DockMenuPicker`.
struct DockMenuCheckRow: View {
    let title: String
    let isSelected: Bool
    /// Sits between the check column and the title, e.g. a bot's avatar.
    var leading: AnyView?
    /// A short explanation under the title, for choices whose name alone is not enough.
    var detail: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: detail == nil ? .center : .firstTextBaseline, spacing: 8) {
                DockIcon(.check, size: 12, color: Color.dockPrimaryText).opacity(isSelected ? 1 : 0).frame(width: 14)
                leading
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1)
                    if let detail {
                        Text(detail).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            // A fixed width wraps it during the popover's own sizing too;
                            // a max width measures one line there and clips the panel's bottom.
                            .frame(width: 240, alignment: .leading)
                    }
                }
                .dockPadding(.vertical, detail == nil ? 0 : 4)
            }
        }
    }
}

/// A choice inside a `DockMenuPicker`; selection comes from the environment.
struct DockMenuOption<Value: Hashable>: View {
    let title: String
    let value: Value
    let leading: AnyView?
    let detail: String?
    @Environment(\.dockMenuSelection) private var selection

    init(_ title: String, value: Value, leading: AnyView? = nil, detail: String? = nil) {
        self.title = title
        self.value = value
        self.leading = leading
        self.detail = detail
    }

    var body: some View {
        DockMenuCheckRow(
            title: title, isSelected: selection?.isSelected(AnyHashable(value)) ?? false, leading: leading,
            detail: detail
        ) {
            selection?.select(AnyHashable(value))
        }
    }
}

/// A themed pop-up picker. `title` is the label of the current selection;
/// `label` puts a leading caption in front, like a form row.
struct DockMenuPicker<Value: Hashable, Content: View>: View {
    var label: String?
    let title: String
    let leading: AnyView?
    let maxTitleWidth: CGFloat?
    let reservedTitles: [String]
    let quietChip: Bool
    @Binding var selection: Value
    let content: Content

    init(
        _ label: String? = nil, title: String, selection: Binding<Value>, leading: AnyView? = nil,
        maxTitleWidth: CGFloat? = nil, reservedTitles: [String] = [], quietChip: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.label = label
        self.title = title
        self.leading = leading
        self.maxTitleWidth = maxTitleWidth
        self.reservedTitles = reservedTitles
        self.quietChip = quietChip
        self._selection = selection
        self.content = content()
    }

    var body: some View {
        let menu = DockMenu {
            DockMenuChoices(selection: $selection) { content }
        } label: {
            if quietChip {
                triggerLabel.dockPill(tint: .dockSecondaryText)
            } else {
                triggerLabel.dockHoverInset()
            }
        }
        .fixedSize()
        .dockPadding(.horizontal, quietChip ? 0 : -DockSpacing.control)
        if let label { DockLabeledRow(label) { menu } } else { menu }
    }

    private var triggerLabel: some View {
        HStack(spacing: 6) {
            leading
            ZStack(alignment: .leading) {
                ForEach(reservedTitles.indices, id: \.self) { index in
                    Text(reservedTitles[index]).hidden()
                }
                Text(title).foregroundStyle(Color.dockPrimaryText)
            }
            .lineLimit(1)
            .frame(maxWidth: maxTitleWidth, alignment: .leading)
            DockIcon(quietChip ? .caretDown : .caretUpDown, size: 11, color: Color.dockMetadataText)
        }
    }
}

/// A themed stand-in for a native `Picker`: choices are plain value/title pairs.
/// `placeholder` shows when the selection matches no option.
struct DockOptionPicker<Value: Hashable>: View {
    var label: String?
    var placeholder = "Choose…"
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var maxTitleWidth: CGFloat? = nil

    var body: some View {
        DockMenuPicker(
            label, title: options.first { $0.value == selection }?.title ?? placeholder, selection: $selection,
            maxTitleWidth: maxTitleWidth
        ) {
            ForEach(options.indices, id: \.self) { DockMenuOption(options[$0].title, value: options[$0].value) }
        }
    }
}

/// Scopes the `DockMenuOption`s inside it to one selection binding.
struct DockMenuChoices<Value: Hashable, Content: View>: View {
    @Binding var selection: Value
    let content: Content

    init(selection: Binding<Value>, @ViewBuilder content: () -> Content) {
        self._selection = selection
        self.content = content()
    }

    var body: some View {
        content.environment(
            \.dockMenuSelection,
            DockMenuSelection(
                isSelected: { $0 == AnyHashable(selection) },
                select: { if let value = $0.base as? Value { selection = value } }
            ))
    }
}

/// A themed segmented control for choosing between a few options inline.
struct DockSegmentedPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    /// Menus pass a shorter segment.
    var height: CGFloat = 30

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                DockTabButton(
                    title: options[index].title, isSelected: selection == options[index].value, height: height
                ) {
                    selection = options[index].value
                }
            }
        }
        .dockTabTrack()
    }
}

struct DockMenuSelection {
    let isSelected: (AnyHashable) -> Bool
    let select: (AnyHashable) -> Void
}

private struct DockMenuDismissKey: EnvironmentKey { nonisolated(unsafe) static var defaultValue: () -> Void = {} }
private struct DockMenuDepthKey: EnvironmentKey { static let defaultValue = 0 }
private struct DockMenuSelectionKey: EnvironmentKey {
    nonisolated(unsafe) static var defaultValue: DockMenuSelection? = nil
}

extension View {
    /// Keep a menu open while its controls update in place.
    func dockMenuKeepOpen() -> some View {
        environment(\.dockMenuDismiss, {})
    }
}

extension EnvironmentValues {
    fileprivate var dockMenuDismiss: () -> Void {
        get { self[DockMenuDismissKey.self] }
        set { self[DockMenuDismissKey.self] = newValue }
    }
    var dockMenuDepth: Int {
        get { self[DockMenuDepthKey.self] }
        set { self[DockMenuDepthKey.self] = newValue }
    }
    fileprivate var dockMenuSelection: DockMenuSelection? {
        get { self[DockMenuSelectionKey.self] }
        set { self[DockMenuSelectionKey.self] = newValue }
    }
}

private struct DockMenuHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct DockMenuPanel<Content: View>: View {
    let content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 1) { content }
                .buttonStyle(DockMenuRowStyle())
                .toggleStyle(DockMenuToggleStyle())
                .labelStyle(DockMenuLabelStyle())
                .frame(minWidth: 190, maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                .dockPadding(6)
                .background(
                    GeometryReader { Color.clear.preference(key: DockMenuHeightKey.self, value: $0.size.height) })
        }
        .onPreferenceChange(DockMenuHeightKey.self) { contentHeight = $0 }
        .frame(height: contentHeight > 0 ? min(contentHeight, 440) : nil)
        .dockMenuSurface()
    }
}

/// A searchable list inside a `DockMenu`: the search field stays pinned while
/// only the rows scroll beneath it. Use it for every filterable menu list.
struct DockMenuSearchList<Rows: View>: View {
    let placeholder: String
    @Binding var query: String
    let isEmpty: Bool
    @ViewBuilder let rows: () -> Rows
    @State private var rowsHeight: CGFloat = 0
    /// Leaves room for the field inside the panel's 440pt cap, so only this list scrolls.
    private var maxRowsHeight: CGFloat { 380 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            DockSearchField(placeholder: placeholder, text: $query).frame(maxWidth: .infinity)
            ScrollView(.vertical, showsIndicators: false) {
                // Lazy, so a row's onAppear means it actually scrolled into view.
                LazyVStack(alignment: .leading, spacing: 1) {
                    if isEmpty { DockMenuNoMatches() }
                    rows()
                }
                .background(
                    GeometryReader { Color.clear.preference(key: DockMenuHeightKey.self, value: $0.size.height) })
            }
            .onPreferenceChange(DockMenuHeightKey.self) { rowsHeight = $0 }
            .frame(height: rowsHeight > 0 ? min(rowsHeight, maxRowsHeight) : nil)
        }
    }
}

struct DockMenuNoMatches: View {
    var body: some View {
        Text("No matches")
            .dockFont(.body)
            .foregroundStyle(Color.dockMetadataText)
            .dockPadding(.horizontal, 8)
            .dockPadding(.vertical, 6)
    }
}

extension View {
    /// The raised popover surface `DockMenu` uses; content popovers beside menus share it.
    func dockMenuSurface() -> some View {
        dockChrome { view, theme in
            let palette = DockThemePalette(theme: theme)
            view.background {
                if theme.style.material == .glass {
                    Color.clear.dockLiquidGlass(Rectangle(), elevated: true)
                } else {
                    palette.opaqueBackground
                    palette.surface
                }
            }
        }
    }
}

private struct DockMenuRowChrome<Content: View>: View {
    @DockChromeTheme private var theme
    let isHovered: Bool
    let tint: Color?
    @ViewBuilder let content: () -> Content

    private var hoverFill: Color {
        DockThemePalette(theme: theme).selectedFill
    }

    var body: some View {
        content()
            .dockFont(.body)
            .foregroundStyle(tint ?? DockThemePalette(theme: theme).primaryText)
            .frame(maxWidth: 340, alignment: .leading)
            .dockPadding(.horizontal, 8)
            .frame(minHeight: 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DockThemeShape(theme: theme, delta: -2)
                    .fill(isHovered ? hoverFill : Color.clear)
                    .dockHighlight(isHovered)
            )
            .contentShape(Rectangle())
    }
}

struct DockMenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { DockMenuRowButton(configuration: configuration) }
}

private struct DockMenuRowButton: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dockMenuDismiss) private var dismiss
    @State private var isHovered = false

    var body: some View {
        DockMenuRowChrome(
            isHovered: (isHovered || configuration.isPressed) && isEnabled,
            tint: configuration.role == .destructive ? Color.dockDestructive : nil
        ) { configuration.label }
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .dockPointerCursor(isEnabled)
        // A gesture on the label competes with the Button's own click and can
        // swallow its action, so dismiss from the pressed -> released
        // transition instead, a turn later so the action has already run.
        .onChange(of: configuration.isPressed) { wasPressed, pressed in
            if wasPressed, !pressed, isEnabled, isHovered { DispatchQueue.main.async { dismiss() } }
        }
    }
}

private struct DockMenuToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                Spacer(minLength: 0)
                DockIcon(
                    configuration.isOn ? .checkSquare : .square, size: 14,
                    color: configuration.isOn ? Color.dockPrimaryText : Color.dockSecondaryText
                )
                .contentTransition(.opacity)
                .dockToggleMotion(configuration.isOn)
            }
        }
        .buttonStyle(DockMenuRowStyle())
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

private struct DockMenuLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.frame(width: 16)
            configuration.title
        }
    }
}

/// Right-click (or Control-click) opens the same themed `DockMenu` popover that
/// a "…" button shows, instead of AppKit's native context menu.
extension View {
    func dockContextMenu<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        modifier(DockContextMenuModifier(menu: content))
    }
}

private struct DockContextMenuModifier<Menu: View>: ViewModifier {
    let menu: () -> Menu
    @State private var hovering = false
    @State private var isOpen = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .overlay { if hovering || isOpen { DockContextMenuHost(isOpen: $isOpen, menu: menu) } }
            .accessibilityAction(.showMenu) { if !DockMenuContent.isEmpty(menu()) { isOpen = true } }
    }
}

/// Rows with their own hover state can defer both the native click target and
/// the popover until needed, so lazy lists never insert them per row as they
/// scroll. Keep the anchor mounted while the menu has focus.
struct DockRowContextMenu<Menu: View>: View {
    let hovering: Bool
    @ViewBuilder let menu: () -> Menu
    @State private var isOpen = false

    var body: some View {
        if hovering || isOpen { DockContextMenuHost(isOpen: $isOpen, menu: menu) }
    }
}

private struct DockContextMenuHost<Menu: View>: View {
    @Binding var isOpen: Bool
    let menu: () -> Menu

    var body: some View {
        SecondaryClickCatcher(hasMenu: { !DockMenuContent.isEmpty(menu()) }, onClick: { isOpen = true })
            .dockPopover(isPresented: $isOpen, arrowEdge: .bottom) {
                DockMenuPanel(content: menu())
                    // Depth 1 makes nested DockMenus render as submenu rows.
                    .environment(\.dockMenuDepth, 1)
                    .environment(\.dockMenuDismiss, { isOpen = false })
            }
    }
}

enum DockMenuContent {
    /// Whether every condition in a menu builder came out false, so a right-click never opens an empty panel.
    /// Anything unrecognized counts as content.
    static func isEmpty(_ content: Any) -> Bool {
        if content is EmptyView { return true }
        let mirror = Mirror(reflecting: content)
        if mirror.displayStyle == .optional { return mirror.children.allSatisfy { isEmpty($0.value) } }
        guard String(describing: type(of: content)).hasPrefix("Tuple"),
            let value = mirror.children.first(where: { $0.label == "value" })?.value
        else { return false }
        return Mirror(reflecting: value).children.allSatisfy { isEmpty($0.value) }
    }
}

/// Transparent overlay that only claims secondary clicks; every other event
/// falls through to the view underneath.
private struct SecondaryClickCatcher: NSViewRepresentable {
    let hasMenu: () -> Bool
    let onClick: () -> Void

    func makeNSView(context: Context) -> NSView { CatcherView(hasMenu: hasMenu, onClick: onClick) }
    func updateNSView(_ view: NSView, context: Context) {
        guard let view = view as? CatcherView else { return }
        view.hasMenu = hasMenu
        view.onClick = onClick
    }

    private final class CatcherView: NSView {
        /// True while a catcher asks what lies beneath it, so catchers never find themselves.
        private static var isProbing = false
        var hasMenu: () -> Bool
        var onClick: () -> Void
        init(hasMenu: @escaping () -> Bool, onClick: @escaping () -> Void) {
            self.hasMenu = hasMenu
            self.onClick = onClick
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        private static func isSecondary(_ event: NSEvent?) -> Bool {
            guard let event else { return false }
            return event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !Self.isProbing, let event = NSApp.currentEvent, Self.isSecondary(event),
                let hit = super.hitTest(point), hasMenu(), !isOverText(event)
            else { return nil }
            return hit
        }

        /// Selectable text keeps its own Copy and Look Up menu.
        private func isOverText(_ event: NSEvent) -> Bool {
            guard let content = window?.contentView, event.window === window else { return false }
            Self.isProbing = true
            defer { Self.isProbing = false }
            let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
            return content.hitTest(point) is NSText
        }
        override func rightMouseDown(with event: NSEvent) { onClick() }
        override func mouseDown(with event: NSEvent) {
            if Self.isSecondary(event) { onClick() } else { super.mouseDown(with: event) }
        }
    }
}
