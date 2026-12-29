import SwiftUI

enum AtlasLayout: String, CaseIterable {
    case columns = "Side by side"
    case slide = "Slide"
    case overlay = "Overlay"
}

struct AtlasPin: Identifiable {
    let id = UUID()
    let point: CGPoint
    let note: String

    var description: String {
        "\(Int(point.x * 100))% across, \(Int(point.y * 100))% down: \(note)"
    }
}

/// One coordinate space for both layers, including the divider and review pins.
struct AtlasComparison<First: View, Second: View>: View {
    let layout: AtlasLayout
    let fraction: CGFloat
    let pins: [AtlasPin]
    @ViewBuilder let first: () -> First
    @ViewBuilder let second: () -> Second
    let mark: (CGPoint) -> Void

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                if layout == .columns {
                    HStack(alignment: .top, spacing: 12) {
                        first().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        Divider()
                        second().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                } else {
                    first().frame(width: size.width, height: size.height, alignment: .topLeading)
                    second().frame(width: size.width, height: size.height, alignment: .topLeading)
                        .opacity(layout == .overlay ? fraction : 1)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: layout == .slide ? fraction * size.width : size.width)
                        }
                    if layout == .slide {
                        Divider().frame(width: 2, height: size.height).offset(x: fraction * size.width)
                    }
                }
                ForEach(Array(pins.enumerated()), id: \.element.id) { index, pin in
                    Text("\(index + 1)").font(.caption.bold()).padding(6)
                        .background(.regularMaterial, in: Circle())
                        .position(x: size.width * pin.point.x, y: size.height * pin.point.y)
                        .accessibilityLabel(pin.description)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped().contentShape(Rectangle())
            .accessibilityAction(named: "Mark center of comparison") { mark(CGPoint(x: 0.5, y: 0.5)) }
            .onTapGesture { location in
                guard size.width > 0, size.height > 0 else { return }
                mark(CGPoint(x: location.x / size.width, y: location.y / size.height))
            }
        }
    }
}
