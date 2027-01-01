import SwiftUI

/// Pin edits only redraw the tray. The live page and Browser toolbar do not subscribe.
struct BrowserReviewTray: View {
    @ObservedObject var pins: BrowserReviewPins
    let host: any BrowserReviewHost
    let model: DockModel
    let session: SessionBrowserKey

    var body: some View {
        if !pins.pins.isEmpty || pins.capturing, let owner = pins.owner, owner.key == session,
            owner == host.reviewOwner || pins.pins.allSatisfy(\.detached),
            owner == BrowserReviewPins.Owner(model: model, url: owner.url)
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
            .dockAlert(
                "Leave this page?",
                isPresented: Binding(
                    get: { pins.pendingNavigation != nil }, set: { if !$0 { pins.pendingNavigation = nil } }),
                presenting: pins.pendingNavigation
            ) { proceed in
                Button("Add to draft") {
                    if host.stageReview(in: model) { proceed() } else { pins.reviewing = true }
                }.disabled(pins.capturing || !pins.pins.contains(where: \.included))
                Button("Discard", role: .destructive) {
                    for pin in pins.pins { pins.remove(pin.id) }
                    host.syncMarkers()
                    proceed()
                }.disabled(pins.capturing)
                Button("Stay", role: .cancel) {}
            } message: { _ in
                Text("Add selected pins to the unsent draft, discard all pins, or stay to review them.")
            }
            .onDisappear { pins.pendingNavigation = nil }
        }
    }

}

struct BrowserReviewEditor: View {
    @State private var expanded = false
    @ObservedObject var pins: BrowserReviewPins
    let host: any BrowserReviewHost
    let model: DockModel
    @State private var stagingFailed = false
    @State private var preview = false

    var body: some View {
        let count = pins.pins.filter(\.included).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Browser storyboard").dockFont(.body, weight: .semibold)
                Spacer()
                Text("\(count) selected").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    BrowserStoryboard(steps: steps, selection: $pins.selected, expanded: $expanded) {
                        pins.edit($0, comment: $1)
                    }
                    inspector
                }
            }.frame(height: expanded ? 530 : 446)
            footer(count: count)
        }
        .frame(minWidth: 300, idealWidth: expanded ? 620 : 464, maxWidth: expanded ? 620 : 464)
        .dockPadding(12)
        .dockMenuSurface()
    }

    private var steps: [BrowserStoryStep<Int>] {
        pins.pins.map { pin in
            BrowserStoryStep(
                id: pin.id, title: pin.detached ? "Detached pin \(pin.id)" : "Pin \(pin.id)",
                note: pin.annotation.comment, viewport: pin.detached ? nil : pin.viewport,
                image: pin.detached ? nil : pin.image, included: pin.included,
                subject: pin.detached ? "" : (pin.annotation.text.isEmpty ? pin.annotation.tag : pin.annotation.text))
        }
    }

    @ViewBuilder private var inspector: some View {
        if let pin = pins.pins.first(where: { $0.id == pins.selected }) {
            controls(pin)
            DockChipFlow(spacing: 8) {
                Toggle(
                    "Include screenshot",
                    isOn: Binding(
                        get: { pin.screenshot },
                        set: {
                            pins.share(pin.id, screenshot: $0, details: pin.details)
                        })
                ).toggleStyle(.dockSwitch).disabled(pin.detached || pin.image == nil)
                Toggle(
                    "Include element details",
                    isOn: Binding(
                        get: { pin.details },
                        set: {
                            pins.share(pin.id, screenshot: pin.screenshot, details: $0)
                        })
                ).toggleStyle(.dockSwitch).disabled(pin.detached || !pin.annotation.capture)
                Button("Note only") { pins.share(pin.id, screenshot: false, details: false) }
                    .buttonStyle(.dockSecondary)
            }
        }
    }

    @ViewBuilder private func footer(count: Int) -> some View {
        if stagingFailed {
            Text("Couldn’t add these pins. Check the chat and try again.")
                .dockFont(.body).foregroundStyle(Color.dockWarning)
        } else {
            Text("Page changes detach notes. Detached selectors are never shared.")
                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Close") { pins.reviewing = false }.buttonStyle(.dockSecondary)
            Button("Preview") { preview = true }.buttonStyle(.dockSecondary).disabled(count == 0)
                .dockPopover(isPresented: $preview, arrowEdge: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: pins.previewText).dockFont(.body).textSelection(.enabled)
                            ForEach(pins.pins.filter { $0.included && $0.screenshot }) { item in
                                if let image = item.image {
                                    Text("Pin \(item.id) screenshot").dockFont(.metadata)
                                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                                }
                            }
                        }
                    }.frame(width: 320, height: 340).dockPadding(12).dockMenuSurface()
                }
            Spacer()
            Button("Add to draft") {
                stagingFailed = !host.stageReview(in: model)
            }
            .buttonStyle(.dockPrimary)
            .disabled(count == 0 || pins.capturing)
        }
    }

    private func controls(_ pin: BrowserReviewPins.Pin) -> some View {
        HStack(spacing: 6) {
            Toggle("Include pin", isOn: Binding(get: { pin.included }, set: { pins.include(pin.id, $0) }))
                .toggleStyle(.dockSwitch)
                .fixedSize()
                .accessibilityLabel("Include pin \(pin.id)")
                .help("Include pin \(pin.id) in the draft")
            Spacer()
            DockToolGroup {
                DockIconButton(icon: .arrowLeft, label: "Move earlier") { pins.move(pin.id, by: -1) }
                    .disabled(pins.pins.first?.id == pin.id)
                DockIconButton(icon: .arrowRight, label: "Move later") { pins.move(pin.id, by: 1) }
                    .disabled(pins.pins.last?.id == pin.id)
            }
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
