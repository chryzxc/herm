import SwiftUI

/// Pins capture the element itself, not the page. Connect to the fitted crop's
/// lower edge; a point inside it would falsely imply a recorded click location.
enum BrowserCaptureAnchor {
    static func edge(image: CGSize, in bounds: CGSize) -> CGPoint {
        guard image.width > 0, image.height > 0 else { return .zero }
        let fit = min(bounds.width / image.width, bounds.height / image.height)
        return CGPoint(
            x: (bounds.width - image.width * fit) / 2 + min(12, image.width * fit / 2),
            y: (bounds.height + image.height * fit) / 2)
    }
}

/// Pin IDs survive reordering. Only included items get a step number in the draft.
struct BrowserStoryStep<ID: Hashable>: Identifiable {
    let id: ID
    let title: String
    let note: String
    let viewport: String?
    let image: CGImage?
    let included: Bool
    var subject = ""

    func draftNumber(in steps: [Self]) -> Int? {
        guard included, let index = steps.firstIndex(where: { $0.id == id }) else { return nil }
        return steps[..<index].filter(\.included).count + 1
    }

    func scrub(in steps: [Self], distance: CGFloat) -> ID {
        guard let index = steps.firstIndex(where: { $0.id == id }), distance.isFinite else { return id }
        let position = (CGFloat(index) - distance / 72).rounded()
        return steps[Int(max(0, min(CGFloat(steps.count - 1), position)))].id
    }
}

struct BrowserStoryboard<ID: Hashable>: View {
    typealias Step = BrowserStoryStep<ID>
    let steps: [Step]
    @Binding var selection: ID?
    @Binding var expanded: Bool
    let edit: (ID, String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var distance: CGFloat = 0
    @FocusState private var focused: ID?

    var body: some View {
        if let selected = steps.first(where: { $0.id == selection }) ?? steps.first {
            let preview = selected.scrub(in: steps, distance: distance)
            let step = steps.first { $0.id == preview } ?? selected
            VStack(alignment: .leading, spacing: 6) {
                filmstrip(active: preview)
                capture(step, selected: selected)
                HStack(spacing: 6) {
                    Image(systemName: "pin.fill").foregroundStyle(Color.dockAccent).accessibilityHidden(true)
                    Text(verbatim: step.title).fontWeight(.semibold).fixedSize()
                    if !step.subject.isEmpty {
                        Text(verbatim: step.subject).lineLimit(1).help(step.subject)
                    }
                    Spacer(minLength: 0)
                    if let viewport = step.viewport {
                        Text(verbatim: viewport).lineLimit(1).truncationMode(.middle)
                            .font(.caption).foregroundStyle(Color.dockSecondaryText).help("Emulated · " + viewport)
                    }
                }
                if preview != selected.id {
                    Text(verbatim: step.note.isEmpty ? "No note" : step.note)
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(
                        "Describe this step…",
                        text: Binding(get: { selected.note }, set: { edit(selected.id, $0) }), axis: .vertical
                    )
                    .id(selected.id).lineLimit(2...4)
                    .textFieldStyle(DockGlassTextFieldStyle(compact: true))
                    .accessibilityLabel("Note for \(selected.title)")
                }
            }
            .font(.system(size: 12)).foregroundStyle(Color.dockPrimaryText)
        }
    }

    private func filmstrip(active: ID) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(steps) { step in
                        let number = step.draftNumber(in: steps)
                        let label = number.map { "Step \($0)" } ?? "Excluded"
                        Button {
                            selection = step.id
                        } label: {
                            cell(step, label: label, active: step.id == active)
                        }
                        .buttonStyle(.dockHover).id(step.id).focusable().focused($focused, equals: step.id)
                        .focusEffectDisabled()
                        .accessibilityLabel("\(label), \(step.title), \(step.note)")
                        .accessibilityAddTraits(active == step.id ? .isSelected : [])
                        .help(step.title + (step.note.isEmpty ? "" : " · " + step.note))
                        .onKeyPress(.return) {
                            selection = step.id
                            return .handled
                        }
                        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                            let next = step.scrub(in: steps, distance: key.key == .leftArrow ? 72 : -72)
                            selection = next
                            focused = next
                            return .handled
                        }
                    }
                }.padding(.vertical, 3).padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)
            .onChange(of: steps.map(\.id), initial: true) { _, _ in proxy.scrollTo(active, anchor: .center) }
            .onChange(of: active) { _, value in
                withAnimation(reduced || distance != 0 ? nil : .dockEase(duration: 0.18)) {
                    proxy.scrollTo(value, anchor: .center)
                }
            }
        }
    }

    private func cell(_ step: Step, label: String, active: Bool) -> some View {
        let stroke: Color = active ? .dockAccent : .dockBorder
        return VStack(spacing: 4) {
            thumbnail(step)
                .frame(width: 96, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .dockWell(radius: 6, stroke: stroke)
            HStack(spacing: 4) {
                Image(systemName: step.included ? "checkmark.circle.fill" : "minus.circle")
                Text(verbatim: label).monospacedDigit()
            }.font(.caption).foregroundStyle(active ? Color.dockPrimaryText : Color.dockSecondaryText)
            Rectangle().fill(Color.dockAccent).frame(height: 3)
                .opacity(active || focused == step.id ? 1 : 0)
        }.frame(width: 96).contentShape(Rectangle())
    }

    @ViewBuilder private func thumbnail(_ step: Step) -> some View {
        if let image = step.image {
            Image(decorative: image, scale: 1).resizable().scaledToFit()
        } else {
            Text(verbatim: step.note.isEmpty ? step.title : step.note)
                .font(.caption).lineLimit(3).padding(6)
        }
    }

    private func capture(_ step: Step, selected: Step) -> some View {
        VStack(spacing: 0) {
            Group {
                if let image = step.image {
                    Button {
                        withAnimation(reduced ? nil : .dockEase(duration: 0.18)) { expanded.toggle() }
                    } label: {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                            .overlay(alignment: .topTrailing) {
                                Image(
                                    systemName: expanded
                                        ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                                )
                                .padding(6).background(Color.dockCanvas, in: Circle()).padding(6)
                            }
                    }
                    .buttonStyle(.dockHover)
                    .accessibilityLabel("\(expanded ? "Collapse" : "Expand") capture for \(step.title)")
                    .help("Click to resize. Drag across the capture to browse steps.")
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "note.text").font(.title2).accessibilityHidden(true)
                        Text("No capture").fontWeight(.semibold)
                        Text("Edit the note below or choose another step.").foregroundStyle(Color.dockSecondaryText)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: expanded ? 292 : 142)
            .dockWell(radius: 8, stroke: distance == 0 ? .dockBorder : .dockAccent)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 8)
                    .updating($distance) { value, state, _ in state = value.translation.width }
                    .onEnded { value in selection = selected.scrub(in: steps, distance: value.translation.width) })
            Color.clear.frame(height: 12)
        }
        .overlay {
            if let image = step.image {
                Canvas { context, size in
                    let point = BrowserCaptureAnchor.edge(
                        image: CGSize(width: image.width, height: image.height),
                        in: CGSize(width: size.width, height: size.height - 12))
                    var leader = Path()
                    leader.move(to: point)
                    leader.addLine(to: CGPoint(x: point.x, y: size.height - 6))
                    leader.addLine(to: CGPoint(x: 6, y: size.height - 6))
                    leader.addLine(to: CGPoint(x: 6, y: size.height))
                    context.stroke(leader, with: .color(.dockAccent), lineWidth: 1.5)
                    let dot = CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)
                    context.fill(Path(ellipseIn: dot), with: .color(.dockAccent))
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}
