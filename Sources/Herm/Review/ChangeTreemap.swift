import SwiftUI

struct ChangeVolume: Identifiable {
    let id: String
    let added: Int
    let removed: Int
    let binary: Bool
    var weight: Double { Double(max(0, added)) + Double(max(0, removed)) }

    static func layout(_ input: [Self], in bounds: CGRect) -> [(file: Self, rect: CGRect)] {
        let files = input.filter { !$0.binary && $0.weight > 0 }.sorted { $0.weight > $1.weight }
        var result: [(Self, CGRect)] = []
        func split(_ slice: ArraySlice<Self>, _ rect: CGRect) {
            guard let first = slice.first else { return }
            guard slice.count > 1 else {
                result.append((first, rect))
                return
            }
            let total = slice.reduce(0.0) { $0 + $1.weight }
            var sum = first.weight
            var cut = slice.startIndex + 1
            while cut < slice.endIndex - 1 && sum < total / 2 {
                sum += slice[cut].weight
                cut += 1
            }
            let horizontal = rect.width >= rect.height
            let parts = rect.divided(
                atDistance: (horizontal ? rect.width : rect.height) * sum / total,
                from: horizontal ? .minXEdge : .minYEdge)
            split(slice[..<cut], parts.slice)
            split(slice[cut...], parts.remainder)
        }
        split(files[...], bounds)
        return result
    }
}

struct ChangeTreemap: View {
    let files: [ChangeVolume]
    let addition: Color
    let deletion: Color
    let open: (String) -> Void

    var body: some View {
        GeometryReader { proxy in
            let tiles = ChangeVolume.layout(files, in: CGRect(origin: .zero, size: proxy.size))
            Canvas { context, size in
                for tile in tiles {
                    let gap = min(2, min(tile.rect.width, tile.rect.height) / 5)
                    let box = tile.rect.insetBy(dx: gap, dy: gap)
                    guard box.width > 0, box.height > 0 else { continue }
                    let file = tile.file
                    let ink = file.added >= file.removed ? addition : deletion
                    let outline = Path(roundedRect: box, cornerRadius: 7)
                    context.fill(outline, with: .color(ink.opacity(0.10)))
                    context.stroke(outline, with: .color(ink.opacity(0.38)), lineWidth: 1)
                    var local = context
                    local.clip(to: outline)
                    let bar = box.divided(atDistance: min(4, box.height), from: .maxYEdge).slice
                    let parts = bar.divided(atDistance: bar.width * Double(file.added) / file.weight, from: .minXEdge)
                    local.fill(Path(parts.slice), with: .color(addition))
                    local.fill(Path(parts.remainder), with: .color(deletion))
                    guard box.width > 56, box.height > 36 else { continue }
                    let fullName = (file.id as NSString).lastPathComponent
                    let capacity = max(4, Int((box.width - 12) / 7))
                    let name = fullName.count > capacity ? String(fullName.prefix(capacity - 1)) + "…" : fullName
                    let roomy = box.height >= 84 && box.width >= 110
                    let label = Text(verbatim: name).font(
                        roomy ? .system(size: 12, weight: .semibold) : .caption.weight(.medium))
                    let inset: CGFloat = roomy ? 12 : 6
                    let origin = CGPoint(x: box.minX + inset, y: box.minY + inset)
                    local.draw(label, at: origin, anchor: .topLeading)
                    let counts = Text("+\(file.added)  −\(file.removed)").font(.caption).monospacedDigit()
                    local.draw(counts, at: CGPoint(x: origin.x, y: origin.y + (roomy ? 21 : 13)), anchor: .topLeading)
                    if roomy {
                        let share = tile.rect.width * tile.rect.height / (size.width * size.height)
                        let portion = Text(share, format: .percent.precision(.fractionLength(0))).font(
                            .title2.weight(.medium)
                        ).monospacedDigit()
                        local.draw(portion, at: CGPoint(x: origin.x, y: box.maxY - 10), anchor: .bottomLeading)
                    }
                }
            }
            .contentShape(Rectangle()).onTapGesture { point in
                if let tile = tiles.first(where: { $0.rect.contains(point) }) { open(tile.file.id) }
            }
            .accessibilityLabel("Files by change volume")
            .accessibilityActions {
                ForEach(tiles.map(\.file)) { file in
                    Button(file.id) { open(file.id) }
                }
            }
            .accessibilityAction(named: "Open largest change") {
                if let file = tiles.first?.file { open(file.id) }
            }
        }
    }
}
