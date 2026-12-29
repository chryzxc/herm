import SwiftUI

/// A bounded, content-free projection. Never take a bitmap of a web view, shell or transcript.
enum InspectorMiniature: Equatable {
    case timeline([Bool])
    case changes(staged: Int, total: Int)
    case reference(String)
    case concealed

    var description: String {
        switch self {
        case .timeline(let turns): "\(turns.count) recent messages"
        case .changes(let staged, let total): "\(staged) staged · \(total) changed"
        case .reference(let title): title
        case .concealed: "Preview hidden"
        }
    }
}

struct InspectorMiniatureView: View {
    let value: InspectorMiniature

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch value {
            case .timeline(let turns):
                ForEach(turns.indices, id: \.self) { index in
                    Capsule().frame(width: turns[index] ? 54 : 100, height: 5)
                        .opacity(turns[index] ? 0.85 : 0.4)
                        .frame(maxWidth: .infinity, alignment: turns[index] ? .trailing : .leading)
                }
            case .changes(let staged, let total):
                HStack(spacing: 3) {
                    ForEach(0..<min(16, total), id: \.self) { index in
                        Capsule().frame(width: 5, height: 24).opacity(index < staged ? 1 : 0.3)
                    }
                }
            case .reference, .concealed: EmptyView()
            }
            Text(value.description).font(.caption).lineLimit(2)
        }
        .frame(width: 180, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.description)
    }
}
