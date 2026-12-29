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
            Canvas { context, _ in
                for tile in tiles {
                    let box = tile.rect.insetBy(dx: 1, dy: 1)
                    guard box.width > 0, box.height > 0 else { continue }
                    let file = tile.file
                    let ink = file.added >= file.removed ? addition : deletion
                    context.fill(Path(box), with: .color(ink.opacity(0.16)))
                    let bar = box.divided(atDistance: min(4, box.height), from: .minYEdge).slice
                    let parts = bar.divided(atDistance: bar.width * Double(file.added) / file.weight, from: .minXEdge)
                    context.fill(Path(parts.slice), with: .color(addition))
                    context.fill(Path(parts.remainder), with: .color(deletion))
                    guard box.width > 56, box.height > 36 else { continue }
                    let fullName = (file.id as NSString).lastPathComponent
                    let capacity = max(4, Int((box.width - 12) / 7))
                    let name = fullName.count > capacity ? String(fullName.prefix(capacity - 1)) + "…" : fullName
                    let label = Text("\(name)\n+\(file.added)  −\(file.removed)").font(.caption).monospacedDigit()
                    var local = context
                    local.clip(to: Path(box))
                    local.draw(label, in: box.insetBy(dx: 6, dy: 7))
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
