import SwiftUI

struct ContextTreemap: View {
    let contributions: [ContextContribution]
    let tint: (Int) -> Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Int?
    @State private var zoom: Int?
    @State private var excluded = Set<Int>()

    var body: some View {
        let map = ContextBreakdown(contributions)
        let members = map.members
        if let selected = members.first(where: { $0.index == selection }) ?? members.first {
            let band = map.groups.first { $0.id == zoom }
            let focused = map.groups.count == 1 && band != nil
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let band {
                        Button(focused ? "All sources" : "All sizes") { zoom = nil }.buttonStyle(.dockLink)
                        Image(systemName: "chevron.right").foregroundStyle(Color.dockSecondaryText)
                        Text(focused ? selected.item.label : band.label).monospacedDigit().lineLimit(1)
                    } else {
                        Text("Estimated tokens").fontWeight(.semibold)
                    }
                    Spacer(minLength: 4)
                    DockMenu(outlined: true) {
                        ForEach(map.groups) { group in
                            DockMenuSection("\(group.label) tokens") {
                                ForEach(group.members) { member in
                                    Button("\(member.item.label) · \(member.item.tokens.formatted())") {
                                        inspect(member, in: group)
                                    }
                                }
                            }
                        }
                    } label: {
                        DockMenuLabel("Inspect")
                    }
                    .fixedSize().accessibilityLabel("Inspect any source by estimated tokens")
                }
                let visible = band.map { group in
                    [focused ? ContextBreakdown.Band(id: group.id, members: [selected]) : group]
                }
                mosaic(visible ?? map.groups, selected: selected.index)
                    .frame(height: 158)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: zoom)
                inspector(selected, map: map)
            }
            .onChange(of: contributions, initial: true) { _, _ in
                selection = nil
                zoom = nil
                excluded.removeAll()
            }
        } else {
            HStack {
                Image(systemName: "rectangle.3.group").font(.title2).foregroundStyle(Color.dockSecondaryText)
                Text("No token estimates for loaded files.").fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Back to chat") { dismiss() }.buttonStyle(.dockSecondary)
            }
        }
    }

    private func inspect(_ member: ContextBreakdown.Member, in band: ContextBreakdown.Band) {
        selection = member.index
        zoom = band.id
    }

    private func mosaic(_ bands: [ContextBreakdown.Band], selected: Int) -> some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let boxes = ContextContribution.tiles(weights: bands.map(\.tokens), in: bounds)
            ForEach(Array(bands.enumerated()), id: \.element.id) { index, band in
                let box = boxes[index]
                if box.width > 4, box.height > 4 {
                    let showHeading = zoom == nil && box.width > 106 && box.height > 60
                    VStack(alignment: .leading, spacing: 0) {
                        if showHeading {
                            Text(band.label).monospacedDigit().lineLimit(1)
                                .foregroundStyle(Color.dockSecondaryText).padding(.horizontal, 5).frame(height: 20)
                        }
                        leaves(band, selected: selected)
                    }
                    .background(Color.dockSurface4).padding(1)
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
                }
            }
        }
    }

    private func leaves(_ band: ContextBreakdown.Band, selected: Int) -> some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let boxes = ContextContribution.tiles(band.members.map(\.item), in: bounds)
            ForEach(Array(band.members.enumerated()), id: \.element.id) { index, member in
                let box = boxes[index]
                if box.width > 3, box.height > 3 {
                    let item = member.item
                    let active = selected == member.index
                    let removed = excluded.contains(member.index)
                    Button {
                        inspect(member, in: band)
                    } label: {
                        let shape = RoundedRectangle(cornerRadius: 4)
                        shape.fill(tint(member.index).opacity(removed ? 0.06 : active ? 0.32 : 0.18))
                            .overlay(alignment: .topLeading) {
                                if box.width > 50, box.height > 30 {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: item.label).fontWeight(.semibold).strikethrough(removed)
                                        if box.height > 48 { Text(item.tokens.formatted()).monospacedDigit() }
                                    }.lineLimit(1).padding(6)
                                }
                            }
                            .overlay {
                                if active { shape.strokeBorder(Color.dockPrimaryText, lineWidth: 1.5) }
                            }
                            .padding(1).contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .frame(width: box.width, height: box.height)
                    .help("\(item.label) · \(item.tokens.formatted()) estimated tokens")
                    .accessibilityLabel("\(item.label), estimated \(item.tokens) tokens")
                    .accessibilityHint(zoom == nil ? "Inspect this source and zoom in" : "Inspect this source")
                    .accessibilityValue(removed ? "Excluded from preview" : "Included in preview")
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .position(x: box.midX, y: box.midY)
                }
            }
        }
    }

    private func inspector(_ selected: ContextBreakdown.Member, map: ContextBreakdown) -> some View {
        let item = selected.item
        let removed = excluded.contains(selected.index)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Circle().fill(tint(selected.index)).frame(width: 8, height: 8)
                Text(verbatim: item.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text("≈\(item.tokens.formatted()) tokens").monospacedDigit().fixedSize()
            }
            if !item.source.isEmpty {
                Text(verbatim: item.source).foregroundStyle(Color.dockSecondaryText)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(removed ? "Restore in preview" : "Preview without") {
                    if removed { excluded.remove(selected.index) } else { excluded.insert(selected.index) }
                }.buttonStyle(.dockSecondary)
                Spacer(minLength: 4)
                if excluded.isEmpty {
                    DockCopyButton(
                        item.source.isEmpty ? item.label : item.source, label: "Copy source",
                        accessibilityLabel: "Copy source for \(item.label)")
                } else {
                    Button("Reset preview") { excluded.removeAll() }.buttonStyle(.dockLink)
                }
            }
            if !excluded.isEmpty {
                let omitted = map.members.filter { excluded.contains($0.index) }.map(\.item.label)
                let remaining = map.remaining(excluding: excluded).formatted()
                Text("≈\(remaining) listed tokens without \(omitted.joined(separator: ", ")).")
                    .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                Text("Preview only. Your chat hasn’t changed.").foregroundStyle(Color.dockSecondaryText)
            }
        }
    }
}
