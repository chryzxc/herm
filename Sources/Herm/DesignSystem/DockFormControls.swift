import SwiftUI

/// A themed stepper: the value's own text, then quiet minus and plus buttons.
struct DockStepper<Value: Strideable>: View where Value.Stride: SignedNumeric {
    let label: String
    /// Hide the text when the row already shows it; `label` stays the accessibility name.
    var showsLabel = true
    @Binding var value: Value
    let range: ClosedRange<Value>
    var step: Value.Stride = 1

    var body: some View {
        HStack(spacing: DockSpacing.control) {
            if showsLabel {
                Text(label)
                Spacer(minLength: 0)
            }
            HStack(spacing: DockSpacing.micro) {
                DockIconButton(icon: .minus, label: "Decrease", size: 24) { move(-step) }
                    .disabled(value <= range.lowerBound)
                DockIconButton(icon: .plus, label: "Increase", size: 24) { move(step) }
                    .disabled(value >= range.upperBound)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(String(describing: value))
        .accessibilityAdjustableAction { move($0 == .increment ? step : -step) }
    }

    private func move(_ delta: Value.Stride) {
        value = min(max(value.advanced(by: delta), range.lowerBound), range.upperBound)
    }
}

/// Edits the day, and optionally the time, of one `Date` in place.
struct DockDateEditor: View {
    @Binding var date: Date
    var showsTime = false
    private let calendar = Calendar.current

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            DockDateGrid(selection: part([.year, .month, .day], keeping: [.hour, .minute]))
            if showsTime {
                HStack {
                    Text("Time").dockFont(.body)
                    Spacer()
                    DockTimePicker(time: part([.hour, .minute], keeping: [.year, .month, .day]))
                }
            }
        }
        .frame(width: 232)
    }

    /// Each control owns its own components, so choosing a time cannot move the day.
    private func part(_ edited: Set<Calendar.Component>, keeping kept: Set<Calendar.Component>) -> Binding<Date> {
        Binding(
            get: { date },
            set: { date = Self.merge($0, edited, into: date, keeping: kept, calendar: calendar) })
    }

    static func merge(
        _ new: Date, _ edited: Set<Calendar.Component>, into old: Date, keeping kept: Set<Calendar.Component>,
        calendar: Calendar
    ) -> Date {
        var parts = calendar.dateComponents(edited, from: new)
        let rest = calendar.dateComponents(kept, from: old)
        for component in kept { parts.setValue(rest.value(for: component), for: component) }
        return calendar.date(from: parts) ?? old
    }
}

/// A button showing the chosen day; it opens `DockDateEditor`.
struct DockDateField: View {
    let label: String
    @Binding var date: Date
    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen = true
        } label: {
            SwiftUI.Label(date.formatted(date: .abbreviated, time: .omitted), icon: .calendarBlank)
        }
        .buttonStyle(.dockSecondary)
        .accessibilityLabel(label)
        .accessibilityValue(date.formatted(date: .long, time: .omitted))
        .dockPopover(isPresented: $isOpen, arrowEdge: .bottom) {
            DockDateEditor(date: $date).dockPadding(DockSpacing.group).dockMenuSurface()
        }
    }
}

/// Picks an opaque artwork color: a swatch that opens hue, saturation and brightness sliders and a hex field.
/// For document content only. App chrome uses `Color.dock*` roles.
struct DockColorField: View {
    let label: String
    @Binding var color: NSColor
    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen = true
        } label: {
            HStack(spacing: DockSpacing.tight) {
                Text(label)
                RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: color))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.dockBorderStrong))
                    .frame(width: 24, height: 14)
            }
        }
        .buttonStyle(.dockSecondary)
        .accessibilityLabel(label)
        .accessibilityValue(DockArtworkFill(color).hex)
        .dockPopover(isPresented: $isOpen, arrowEdge: .bottom) {
            DockColorEditor(color: $color).dockPadding(DockSpacing.group).dockMenuSurface()
        }
    }
}

private struct DockColorEditor: View {
    @Binding var color: NSColor
    /// Kept here because gray and black carry no hue to read back.
    @State private var hue: Double
    @State private var saturation: Double
    @State private var brightness: Double
    @State private var hex: String

    init(color: Binding<NSColor>) {
        _color = color
        let value = color.wrappedValue.usingColorSpace(.sRGB) ?? .black
        _hue = State(initialValue: value.hueComponent)
        _saturation = State(initialValue: value.saturationComponent)
        _brightness = State(initialValue: value.brightnessComponent)
        _hex = State(initialValue: DockArtworkFill(value).hex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            slider("Hue", $hue)
            slider("Saturation", $saturation)
            slider("Brightness", $brightness)
            HStack {
                Text("Hex").frame(width: 76, alignment: .leading)
                TextField("Hex", text: $hex).textFieldStyle(.dockGlass).onSubmit(applyHex)
            }
        }
        .dockFont(.body)
        .frame(width: 232)
    }

    private func slider(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title).frame(width: 76, alignment: .leading)
            DockSlider(
                value: Binding(
                    get: { value.wrappedValue },
                    set: {
                        value.wrappedValue = $0
                        color = NSColor(
                            colorSpace: .sRGB, hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
                        hex = DockArtworkFill(color).hex
                    }), range: 0...1
            ).accessibilityLabel(title)
        }
    }

    private func applyHex() {
        guard let value = DockArtworkFill(typed: hex)?.color else {
            hex = DockArtworkFill(color).hex
            return
        }
        color = value
        hue = value.hueComponent
        saturation = value.saturationComponent
        brightness = value.brightnessComponent
        hex = DockArtworkFill(value).hex
    }
}

/// A single-selection list: click or use the arrow keys. Replaces the native `List(selection:)`.
struct DockSelectionList<Row: View>: View {
    let items: [String]
    @Binding var selection: String?
    @ViewBuilder let row: (String) -> Row
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items, id: \.self) { item in
                        Button {
                            selection = item
                            focused = true
                        } label: {
                            row(item).dockListRow(isHighlighted: selection == item)
                        }
                        .buttonStyle(.dockHover)
                        .accessibilityAddTraits(selection == item ? .isSelected : [])
                        .id(item)
                    }
                }
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.downArrow) { move(1) }
            .onChange(of: selection, initial: true) { _, item in
                if let item { proxy.scrollTo(item) }
            }
        }
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard let next = Self.neighbor(of: selection, in: items, delta: delta) else { return .ignored }
        selection = next
        return .handled
    }

    static func neighbor(of selection: String?, in items: [String], delta: Int) -> String? {
        guard let index = selection.flatMap(items.firstIndex(of:)) else { return items.first }
        let next = index + delta
        return items.indices.contains(next) ? items[next] : nil
    }
}

/// A label and its value or control on one line, without the native form layout.
struct DockLabeledRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DockSpacing.control) {
            Text(label)
            Spacer(minLength: 0)
            content
        }
    }
}

extension DockLabeledRow where Content == Text {
    init(_ label: String, value: String) {
        self.init(label) { Text(value).foregroundStyle(Color.dockSecondaryText) }
    }
}
