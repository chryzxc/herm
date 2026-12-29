import SwiftUI

enum ConversationPlayhead {
    // Keep the ruler fixed under the pointer for the entire drag. Avoid a last page of one clip.
    static func page(position: Int, count: Int, columns: Int) -> Range<Int> {
        let start = position / columns * columns
        if count > columns, columns > 2, count % columns == 1 {
            if position >= count - 2 { return (count - 2)..<count }
            return start..<min(start + columns, count - 2)
        }
        return start..<min(start + columns, count)
    }

    static func index(x: CGFloat, width: CGFloat, range: Range<Int>) -> Int {
        guard width > 0, !range.isEmpty else { return range.lowerBound }
        let offset = Int(min(1, max(0, x / width)) * CGFloat(range.count))
        return min(range.upperBound - 1, range.lowerBound + offset)
    }
}

enum ConversationLane: String, CaseIterable {
    case chat = "Chat"
    case agents = "Agents"
    case tools = "Tools"
    case files = "Files"
    case outputs = "Outputs"

    var icon: String {
        switch self {
        case .chat: "bubble.left"
        case .agents: "person.2"
        case .tools: "wrench"
        case .files: "folder"
        case .outputs: "doc.richtext"
        }
    }

    var ink: Color {
        switch self {
        case .chat: .dockAccent
        case .agents: .dockMergedFill
        case .tools: .dockReviewFill
        case .files: .dockInfoFill
        case .outputs: .dockSuccessFill
        }
    }

    var height: CGFloat { self == .chat ? 46 : 29 }
}

struct ConversationTimeline<TileStyle: ButtonStyle>: View {
    let frames: [ConversationFrame]
    @Binding var position: Int
    let baseline: Int?
    @Binding var solo: ConversationLane?
    let tileStyle: TileStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @GestureState private var dragging = false

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < 400
            let gutter: CGFloat = narrow ? 32 : 86
            let width = max(1, geometry.size.width - gutter)
            let columns = max(2, Int(width / (narrow ? 86 : 94)))
            let page = ConversationPlayhead.page(position: position, count: frames.count, columns: columns)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    headers(narrow: narrow).frame(width: gutter)
                    plot(page, width: width)
                }
                if frames.count > columns {
                    overview(width: geometry.size.width, page: page)
                }
            }
        }
        .frame(height: 208)
    }

    private func headers(narrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ConversationLane.allCases, id: \.self) { lane in
                Button {
                    solo = solo == lane ? nil : lane
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: lane.icon).frame(width: 18)
                        if !narrow { Text(lane.rawValue) }
                    }
                    .foregroundStyle(solo == lane ? Color.dockPrimaryText : Color.dockSecondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: lane.height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(tileStyle)
                .accessibilityLabel(solo == lane ? "Show all tracks" : "Inspect \(lane.rawValue) track")
                .accessibilityAddTraits(solo == lane ? .isSelected : [])
                .help(solo == lane ? "Show all tracks" : "Inspect \(lane.rawValue) track")
            }
        }.padding(.top, 26)
    }

    private func plot(_ page: Range<Int>, width: CGFloat) -> some View {
        let stride = width / CGFloat(page.count)
        let frame = frames[position]
        let failure = frame.read().hasFailure ? ", failure" : ""
        return HStack(spacing: 0) {
            ForEach(page, id: \.self) { index in
                column(index).frame(width: stride)
            }
        }
        .overlay(alignment: .topLeading) {
            // Run along the leading seam, never through the recorded text.
            VStack(spacing: 0) {
                Image(systemName: "arrowtriangle.down.fill").font(.caption)
                Rectangle().frame(width: dragging ? 3 : 2, height: 174)
            }
            .foregroundStyle(Color.dockAccent)
            .offset(x: CGFloat(position - page.lowerBound) * stride - 4)
            .animation(reduceMotion || dragging ? nil : .easeOut(duration: 0.13), value: position)
        }
        .contentShape(Rectangle())
        .gesture(scrub(width: width, range: page))
        .focusable().focusEffectDisabled().focused($focused)
        .onKeyPress(.leftArrow) {
            step(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            step(1)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Message playhead")
        .accessibilityValue("\(position + 1) of \(frames.count), \(frame.label)\(failure)")
        .accessibilityAdjustableAction { direction in step(direction == .increment ? 1 : -1) }
    }

    private func column(_ index: Int) -> some View {
        let frame = frames[index]
        let moment = frame.read()
        let selected = index == position
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                if moment.hasFailure {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.dockWarning)
                } else if baseline == index {
                    Image(systemName: "flag.fill")
                }
                Text("\(index + 1)  \(frame.label)").monospacedDigit().lineLimit(1)
            }
            .fontWeight(selected ? .semibold : .regular)
            .foregroundStyle(selected ? Color.dockPrimaryText : Color.dockSecondaryText)
            .frame(height: 26)
            ForEach(ConversationLane.allCases, id: \.self) { lane in
                let text = moment.clip(for: lane)
                let image = lane == .chat ? frame.image : nil
                let filled = !text.isEmpty || image != nil
                let color = lane == .tools && moment.steps.contains(where: \.failed) ? Color.dockWarning : lane.ink
                RoundedRectangle(cornerRadius: 4)
                    .fill(filled ? color.opacity(selected ? 0.26 : 0.14) : Color.dockSurface4)
                    .overlay(alignment: .leading) {
                        if let image {
                            Image(nsImage: image).resizable().scaledToFit().padding(3)
                        } else if filled {
                            HStack(spacing: 3) {
                                Text(verbatim: text).lineLimit(lane == .chat ? 2 : 1)
                                if lane == .tools && moment.steps.count > 1 {
                                    Text("+\(moment.steps.count - 1)").monospacedDigit().fixedSize()
                                }
                            }.padding(.horizontal, 6)
                        }
                    }
                    .padding(2).frame(height: lane.height)
                    .opacity(solo == nil || solo == lane ? 1 : 0.42)
            }
        }
        .background(Color.dockAccent.opacity(selected ? (dragging ? 0.15 : 0.06) : 0))
        .overlay {
            if selected || index == baseline {
                Rectangle().strokeBorder(
                    selected ? Color.dockAccent : Color.dockSecondaryText,
                    style: StrokeStyle(lineWidth: selected && focused ? 3 : 1.5, dash: selected ? [] : [4, 3]))
            }
        }
    }

    private func overview(width: CGFloat, page: Range<Int>) -> some View {
        let unit = width / CGFloat(frames.count)
        return ZStack(alignment: .leading) {
            Rectangle().fill(Color.dockBorderLight).frame(height: 4)
            Rectangle().fill(Color.dockSecondaryText.opacity(0.4)).frame(width: unit * CGFloat(page.count), height: 6)
                .offset(x: unit * CGFloat(page.lowerBound))
            Circle().fill(Color.dockAccent).frame(width: 10, height: 10)
                .offset(x: (width - 10) * CGFloat(position) / CGFloat(frames.count - 1))
        }
        .frame(height: 20).contentShape(Rectangle())
        .gesture(scrub(width: width, range: frames.indices))
        .help("Scrub all loaded messages").accessibilityHidden(true)
    }

    private func scrub(width: CGFloat, range: Range<Int>) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                focused = true
                position = ConversationPlayhead.index(x: value.location.x, width: width, range: range)
            }
    }

    private func step(_ delta: Int) {
        position = min(frames.count - 1, max(0, position + delta))
    }
}
