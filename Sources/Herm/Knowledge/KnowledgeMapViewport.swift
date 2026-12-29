import SwiftUI

/// Both evidence maps use the same pointer anchoring and bounds as the plan canvas.
struct KnowledgeMapViewport<Content: View>: View {
    let items: [String]
    let selection: String
    let select: (String) -> Void
    @ViewBuilder let content: (CGSize) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var camera = SpecMapViewport()
    @FocusState private var focused: Bool
    @GestureState private var translation: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            let size = CGSize(width: geometry.size.width, height: max(1, geometry.size.height - 50))
            let current = moved(translation, size)
            ZStack(alignment: .bottom) {
                ZStack(alignment: .topLeading) {
                    Color.dockCanvas
                    content(size)
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(current.zoom, anchor: .topLeading).offset(current.pan)

                    SpecMapZoomInput { factor, point in zoom(factor, point, size) }
                }
                .frame(width: size.width, height: size.height).clipped().contentShape(Rectangle())
                .focusable().focusEffectDisabled().focused($focused)
                .overlay {
                    if focused || translation != .zero {
                        Rectangle().strokeBorder(Color.dockAccent, lineWidth: 1).allowsHitTesting(false)
                    }
                }
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                    guard let index = items.firstIndex(of: selection) else { return .ignored }
                    let next = index + (press.key == .leftArrow || press.key == .upArrow ? -1 : 1)
                    guard items.indices.contains(next) else { return .ignored }
                    camera = SpecMapViewport()
                    select(items[next])
                    return .handled
                }
                .onKeyPress(keys: ["+", "=", "-", "0"]) { press in
                    if press.key == "0" {
                        camera = SpecMapViewport()
                    } else {
                        step(press.key == "-" ? 0.8 : 1.25, size)
                    }
                    return .handled
                }
                .accessibilityHint("Arrow keys select items. Plus and minus zoom. Zero fits the map.")
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4)
                        .updating($translation) { drag, delta, _ in delta = drag.translation }
                        .onEnded { camera = moved($0.translation, size) }
                )
                .padding(.bottom, 50)
                DockFloatingToolbar {
                    DockIconButton(icon: .minus, label: "Zoom out") { step(0.8, size) }
                        .disabled(camera.zoom <= 1)
                    Text("\(Int((camera.zoom * 100).rounded()))%").monospacedDigit().dockToolInset()
                    DockIconButton(icon: .plus, label: "Zoom in") { step(1.25, size) }
                        .disabled(!camera.canZoomIn)
                    DockToolDivider()
                    DockIconButton(icon: .arrowsOutSimple, label: "Fit map") {
                        withAnimation(reduced ? nil : .dockEase(duration: 0.18)) { camera = SpecMapViewport() }
                    }
                }.padding(.bottom, 7)
            }
            .onChange(of: size) { camera = SpecMapViewport() }
            .onChange(of: items) { camera = SpecMapViewport() }
        }
    }

    private func moved(_ delta: CGSize, _ size: CGSize) -> SpecMapViewport {
        var next = camera
        next.pan.width += delta.width
        next.pan.height += delta.height
        return constrained(next, size)
    }

    private func constrained(_ next: SpecMapViewport, _ size: CGSize) -> SpecMapViewport {
        let margin: CGFloat = 24
        var result = next
        result.pan.width = min(margin, max(size.width * (1 - next.zoom) - margin, next.pan.width))
        result.pan.height = min(margin, max(size.height * (1 - next.zoom) - margin, next.pan.height))
        return result
    }

    private func step(_ factor: CGFloat, _ size: CGSize) {
        withAnimation(reduced ? nil : .dockEase(duration: 0.18)) {
            zoom(factor, CGPoint(x: size.width / 2, y: size.height / 2), size)
        }
    }

    private func zoom(_ factor: CGFloat, _ anchor: CGPoint, _ size: CGSize) {
        let next = camera.zoomed(by: factor, at: anchor)
        camera = next.zoom <= 1 ? SpecMapViewport() : constrained(next, size)
    }
}
