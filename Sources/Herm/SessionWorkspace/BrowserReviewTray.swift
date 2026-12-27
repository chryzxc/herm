import SwiftUI

/// Pin edits only redraw the tray. The live page and Browser toolbar do not subscribe.
struct BrowserReviewTray: View {
    @ObservedObject var pins: BrowserReviewPins
    let host: any BrowserReviewHost
    let model: DockModel
    let session: SessionBrowserKey

    var body: some View {
        if !pins.pins.isEmpty || pins.capturing, let owner = pins.owner, owner.key == session,
            owner == host.reviewOwner, owner == BrowserReviewPins.Owner(model: model, url: owner.url)
        {
            DockFloatingToolbar {
                if pins.capturing {
                    DockLoadingIndicator().controlSize(.mini).accessibilityLabel("Capturing pin")
                }
                Button("Review pins (\(pins.pins.count))") { pins.reviewing = true }
                    .buttonStyle(.dockSecondary)
                    .disabled(pins.pins.isEmpty)
                    .dockPopover(isPresented: $pins.reviewing, arrowEdge: .bottom) {
                        BrowserReviewEditor(pins: pins, host: host, model: model)
                    }
            }
        }
    }

}

struct BrowserReviewEditor: View {
    @Environment(\.dockWorkspaceScale) private var scale
    @ObservedObject var pins: BrowserReviewPins
    let host: any BrowserReviewHost
    let model: DockModel
    @State private var stagingFailed = false

    var body: some View {
        let count = pins.pins.filter(\.included).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Review pins").dockFont(.body, weight: .semibold)
                Spacer()
                Text("\(count) selected").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(pins.pins) { pin in row(pin) }
                    }
                }
                .frame(height: min(208, DockWorkspaceScale.points(CGFloat(pins.pins.count) * 50, scale: scale)))
                .onChange(of: pins.selected, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            if let pin = pins.pins.first(where: { $0.id == pins.selected }) {
                HStack {
                    Text("Note for pin \(pin.id)").dockFont(.body, weight: .medium)
                    Spacer()
                    Text(pin.image == nil ? "No screenshot" : "Screenshot included")
                        .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                }
                TextField(
                    "Describe the change…",
                    text: Binding(
                        get: { pins.pins.first { $0.id == pin.id }?.annotation.comment ?? "" },
                        set: { pins.edit(pin.id, comment: $0) }),
                    axis: .vertical
                )
                .id(pin.id)
                .lineLimit(2...4)
                .textFieldStyle(DockGlassTextFieldStyle(compact: true))
                .accessibilityLabel("Note for pin \(pin.id)")
            }
            if stagingFailed {
                Text("Couldn’t add these pins. Check the chat and try again.")
                    .dockFont(.body).foregroundStyle(Color.dockWarning)
            } else {
                Text("Up to \(BrowserReviewPins.maximumCount) pins. Leaving the page clears unstaged pins.")
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Close") { pins.reviewing = false }.buttonStyle(.dockSecondary)
                Spacer()
                Button("Add \(count) pin\(count == 1 ? "" : "s") to draft") {
                    stagingFailed = !host.stageReview(in: model)
                }
                .buttonStyle(.dockPrimary)
                .disabled(count == 0 || pins.capturing)
            }
        }
        .frame(width: 340)
        .dockPadding(12)
        .dockMenuSurface()
    }

    private func row(_ pin: BrowserReviewPins.Pin) -> some View {
        let selected = pins.selected == pin.id
        return HStack(spacing: 6) {
            Button {
                pins.selected = pin.id
            } label: {
                HStack(spacing: 8) {
                    Text("\(pin.id)").monospacedDigit().dockPill()
                    if let image = pin.image {
                        Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: 30, height: 26)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: pin.annotation.text.isEmpty ? pin.annotation.tag : pin.annotation.text)
                            .dockFont(.body, weight: .medium)
                        if !pin.annotation.comment.isEmpty {
                            Text(verbatim: pin.annotation.comment).dockFont(.metadata)
                                .foregroundStyle(Color.dockSecondaryText)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .dockListRow(isHighlighted: selected)
            }
            .buttonStyle(.dockHover)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help("Edit pin \(pin.id) · \(pin.annotation.selector)")
            Toggle(isOn: Binding(get: { pin.included }, set: { pins.include(pin.id, $0) })) {
                EmptyView()
            }
            .toggleStyle(.dockSwitch)
            .fixedSize()
            .accessibilityLabel("Include pin \(pin.id)")
            .help("Include pin \(pin.id) in the draft")
            DockIconButton(
                icon: .trash, label: "Remove pin \(pin.id)", size: 24,
                style: DockThemePalette(theme: DockThemeRuntime.current)
            ) {
                pins.remove(pin.id)
                host.syncMarkers()
            }
        }
    }
}
