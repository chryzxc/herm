import SwiftUI

/// A value chip, without the lifecycle dot used by status pills.
struct DockMetadataPill: View {
    @DockChromeTheme private var theme
    let text: String
    var language: String? = nil
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    var navigationIcon: Ph? = nil
    var colorHex: String? = nil
    var compact = false
    private var labelColor: DockMetadataPillColor? { colorHex.flatMap(DockMetadataPillColor.init) }

    var body: some View {
        HStack(spacing: DockSpacing.micro) {
            if let language, let image = ArtifactFileIcon.image(forLanguage: language) {
                Image(nsImage: image)
                    .renderingMode(
                        theme == .mono || theme == .eInk ? .template : .original
                    )
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(
                        width: DockWorkspaceScale.points(14, scale: workspaceScale),
                        height: DockWorkspaceScale.points(14, scale: workspaceScale)
                    )
                    .foregroundStyle(Color.dockSecondaryText)
                    .accessibilityHidden(true)
            }
            if let labelColor {
                Circle().fill(labelColor.background).frame(width: 8, height: 8).accessibilityHidden(true)
            }
            Text(text)
                .underline(navigationIcon != nil)
                .fixedSize(horizontal: false, vertical: true)
            if let navigationIcon {
                DockIcon(navigationIcon, size: 12, color: .dockAccent)
            }
        }
        .foregroundStyle(navigationIcon == nil ? Color.dockPrimaryText : Color.dockAccent)
        .dockPill(compact: compact, outline: .dockBorderLight)
    }
}

/// Provider label colors render as a dot on a neutral chip so they never fight the skin.
struct DockMetadataPillColor {
    let red: Double
    let green: Double
    let blue: Double
    let luminance: Double
    var usesWhiteText: Bool { 1.05 / (luminance + 0.05) > (luminance + 0.05) / 0.05 }
    var contrastRatio: Double { usesWhiteText ? 1.05 / (luminance + 0.05) : (luminance + 0.05) / 0.05 }
    var background: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }
    var foreground: Color { usesWhiteText ? .white : .black }
    init?(hex: String) {
        let value = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard value.count == 6,
            value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
            let rgb = UInt32(value, radix: 16)
        else { return nil }
        red = Double((rgb >> 16) & 255) / 255
        green = Double((rgb >> 8) & 255) / 255
        blue = Double(rgb & 255) / 255
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}

/// Wraps chips onto as many rows as the width needs.
struct DockChipFlow: Layout {
    var spacing: CGFloat = DockSpacing.tight
    /// Report the width the chips occupy instead of the whole proposal, so a
    /// container (a message bubble) hugs its content. An empty flow is zero wide.
    var hugsContent = false

    struct Cache {
        let ideal: [CGSize]
        var width: CGFloat?
        var spacing: CGFloat?
        var frames: [CGRect] = []
        var size = CGSize.zero
    }

    // SwiftUI replaces the cache when the children change. Reuse one intrinsic
    // measurement per child across width probes, wrapping and placement.
    func makeCache(subviews: Subviews) -> Cache {
        Cache(ideal: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? .infinity
        arrange(width: width, subviews, cache: &cache)
        return CGSize(width: hugsContent || !width.isFinite ? cache.size.width : width, height: cache.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        arrange(width: bounds.width, subviews, cache: &cache)
        for (index, frame) in cache.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: min(bounds.width, cache.ideal[index].width), height: nil))
        }
    }

    /// Items in one row share a vertical center, so a 28pt button and shorter
    /// inline links or pills line up instead of hanging from the row's top.
    private func arrange(width: CGFloat, _ subviews: Subviews, cache: inout Cache) {
        guard cache.width != width || cache.spacing != spacing else { return }
        cache.width = width
        cache.spacing = spacing
        cache.frames.removeAll(keepingCapacity: true)
        var rowStart = 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        func centerRow() {
            for index in rowStart..<cache.frames.count {
                let adjustment = (rowHeight - cache.frames[index].height) / 2
                cache.frames[index].origin.y += adjustment
            }
        }
        for (index, ideal) in cache.ideal.enumerated() {
            let size =
                ideal.width <= width
                ? ideal : subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                centerRow()
                rowStart = cache.frames.count
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            cache.frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        centerRow()
        cache.size = CGSize(width: maxX, height: y + rowHeight)
    }
}
