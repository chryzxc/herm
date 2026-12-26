import SwiftUI

/// Shared inventory for every integration category.
struct IntegrationInventoryList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            content
        }
    }
}

struct IntegrationInventoryRow<Icon: View>: View {
    let title: String
    let detail: String
    var status: (DockStatusTone, String)?
    var builtin = false
    var official = false
    var stars: Int?
    var update = false
    /// Hermes' grouping for the item (a plugin's category folder or catalog category).
    var category: String?
    /// Static fact about the item, shown as plain metadata (e.g. whether a Desktop page opens in Herm).
    var tag: String?
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let icon: Icon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon.accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        identity.frame(minWidth: 210, idealWidth: 210, maxWidth: .infinity, alignment: .leading)
                        metadata.frame(width: 172, alignment: .leading)
                        state.frame(width: 144, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        identity
                        state
                        metadata
                    }
                }
                DockIcon(.caretRight, size: 12, color: .dockMetadataText)
            }
            .multilineTextAlignment(.leading)
            .dockPadding(.vertical, 4)
            .dockListRow(isHighlighted: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel("Show details for \(title)")
        .accessibilityValue(
            [
                status?.1, category, builtin ? "Built-in" : nil, official ? "Official" : nil, tag,
                stars.map { "\($0) GitHub stars" }, update ? "Update available" : nil,
            ]
            .compactMap { $0 }.joined(separator: ", "))
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).dockFont(.body, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
                .lineLimit(1).truncationMode(.middle).help(title)
            if !detail.isEmpty {
                Text(detail).dockFont(.body).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var state: some View {
        if status != nil || update {
            VStack(alignment: .leading, spacing: 4) {
                if let status {
                    HStack(spacing: 6) {
                        DockStatusDot(tone: status.0, size: 6, pulses: status.0 == .working)
                        Text(status.1).contentTransition(.opacity)
                    }
                }
                if update && status?.0 != .working {
                    Label("Update available", systemImage: "arrow.up.circle").foregroundStyle(Color.dockAccent)
                }
            }
            .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            .animation(DockMotion.animation(reduceMotion: reduceMotion), value: status?.1)
        }
    }

    @ViewBuilder private var metadata: some View {
        if category != nil || official || builtin || tag != nil || stars != nil {
            DockChipFlow(spacing: 6) {
                if let category { Text(category).dockPill(compact: true) }
                if official { Text("Official") }
                if builtin { Text("Built-in") }
                if let tag { Text(tag) }
                if let stars { IntegrationStars(count: stars) }
            }
            .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
        }
    }
}

/// GitHub stars as a compact count; the exact number is in the tooltip.
struct IntegrationStars: View {
    let count: Int

    var body: some View {
        HStack(spacing: 3) {
            DockIcon(.star, size: 11, color: .dockMetadataText)
            Text(count.formatted(.number.notation(.compactName))).monospacedDigit()
        }
        .fixedSize()
        .help("\(count.formatted()) GitHub stars")
    }
}

/// Static source mark: the item ships with Hermes Agent rather than being user-added.
struct IntegrationBuiltinPill: View {
    var body: some View {
        DockStatusPill(tone: .inactive, text: "Built-in", symbol: .shieldCheck)
            .help("Ships with Hermes Agent")
    }
}

/// Square glyph tile used as the leading icon on integration cards.
struct IntegrationCardIcon: View {
    let symbol: Ph

    var body: some View {
        DockIcon(symbol, size: 18, color: .dockSecondaryText)
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
    }
}

/// Catalog artwork is optional. Failed or unsupported images retain the category glyph.
struct IntegrationArtwork: View {
    let identifier: String
    let title: String
    let url: URL?
    let symbol: Ph
    let size: CGFloat

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit().dockPadding(5)
                    } else {
                        fallback
                    }
                }
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .dockWell(.sunken, radius: DockLayout.controlRadius)
        .accessibilityHidden(true)
    }

    private var fallback: some View {
        Group {
            if let mark = IntegrationIcon.resolve(identifier) ?? IntegrationIcon.resolve(title),
                let image = mark.image
            {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .foregroundStyle(Color.dockPrimaryText)
                    .dockPadding(size * 0.14)
            } else {
                DockIcon(
                    IntegrationIcon.symbol(for: identifier, fallback: symbol),
                    size: size * 0.56, color: DockAccentColor.identity(for: identifier).color)
            }
        }
    }
}

struct IntegrationLibraryHeader: View {
    let title: String
    let summary: String
    let symbol: Ph
    var purpose = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    heading
                    Spacer(minLength: 0)
                    totals
                }
                VStack(alignment: .leading, spacing: 4) {
                    heading
                    totals
                }
            }
            if !purpose.isEmpty {
                Text(purpose).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 8) {
            DockIcon(symbol, size: 16, color: .dockSecondaryText)
            Text(title).dockFont(.pageTitle, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
        }
    }

    private var totals: some View {
        Text(summary).dockFont(.metadata).monospacedDigit().foregroundStyle(Color.dockSecondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The inventory remains usable beside details; narrow windows show one pane at a time.
struct IntegrationLibraryLayout<Header: View, Library: View, Inspector: View>: View {
    let showsDetail: Bool
    let close: () -> Void
    @ViewBuilder let header: Header
    @ViewBuilder let library: Library
    @ViewBuilder let inspector: Inspector

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if !showsDetail || geometry.size.width >= 800 {
                    header.frame(maxWidth: .infinity, alignment: .leading)
                        .dockPadding(.horizontal, 20).dockPadding(.vertical, 14)
                    Color.dockBorderLight.frame(height: DockLayout.hairline)
                }
                AdaptiveSplit(
                    breakpoint: 800, primaryMinWidth: 340,
                    primaryIdealWidth: max(340, geometry.size.width - 520), secondaryMinWidth: 400,
                    showsSecondary: showsDetail, onBack: close
                ) {
                    library.dockPadding(.horizontal, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } secondary: {
                    inspector
                }
            }
        }
    }
}

struct IntegrationStatusPicker: View {
    @Binding var selection: IntegrationStatusFilter
    let options: [IntegrationStatusFilter]

    var body: some View {
        DockMenuPicker(title: selection.title, selection: $selection) {
            ForEach(options) { DockMenuOption($0.title, value: $0) }
        }.fixedSize()
    }
}

struct IntegrationFilterEmptyState: View {
    let clear: () -> Void

    var body: some View {
        DockEmptyState(
            title: "No integrations match this status",
            detail: "Choose another status or show the full inventory."
        ) {
            Button("Show all statuses", action: clear).buttonStyle(.dockSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).dockPadding(20)
    }
}
