import SwiftUI

enum DesignFormat: String, CaseIterable {
    case desktop = "Desktop"
    case phone = "Phone"
    case square = "Square"
    case letter = "Letter"

    var size: CGSize {
        switch self {
        case .desktop: CGSize(width: 1440, height: 900)
        case .phone: CGSize(width: 390, height: 844)
        case .square: CGSize(width: 1080, height: 1080)
        case .letter: CGSize(width: 612, height: 792)
        }
    }

    var dimensions: String { "\(Int(size.width)) × \(Int(size.height))" }
}

struct DesignStarter: View {
    @ObservedObject var workspace: DesignWorkspace

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 14) {
                VStack(spacing: 4) {
                    Text("Start a canvas").dockFont(.body, weight: .semibold)
                    Text("Pick an artboard or describe your idea in chat.")
                        .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        ForEach(DesignFormat.allCases, id: \.self) { tile($0) }
                    }.fixedSize()
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            tile(.desktop)
                            tile(.phone)
                        }
                        HStack(spacing: 8) {
                            tile(.square)
                            tile(.letter)
                        }
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
            Menu {
                ForEach(DesignFormat.allCases, id: \.self) { format in
                    Button(format.rawValue + " · " + format.dimensions) { workspace.addBoard(format: format) }
                }
            } label: {
                DockIconLabel("Add artboard", icon: .plus)
            }
            .menuStyle(.borderlessButton).fixedSize()
        }.disabled(!workspace.editable)
    }

    private func tile(_ format: DesignFormat) -> some View {
        Button {
            workspace.addBoard(format: format)
        } label: {
            VStack(spacing: 4) {
                Canvas { context, size in
                    let ratio = min((size.width - 10) / format.size.width, (size.height - 6) / format.size.height)
                    let width = format.size.width * ratio
                    let height = format.size.height * ratio
                    let page = CGRect(
                        x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
                    let outline = Path(roundedRect: page, cornerRadius: 3)
                    context.fill(outline, with: .color(.dockCanvas))
                    context.stroke(outline, with: .color(.dockBorder), lineWidth: 1)
                    let start = page.minY + height * (format == .letter ? 0.16 : 0.48)
                    for (line, fraction) in [0.68, 0.5, 0.34].enumerated() {
                        let rect = CGRect(
                            x: page.minX + width * 0.12, y: start + CGFloat(line) * 5, width: width * fraction,
                            height: line == 0 ? 3 : 2)
                        context.fill(
                            Path(roundedRect: rect, cornerRadius: 1),
                            with: .color(line == 0 ? .dockPrimaryText : .dockSecondaryText))
                    }
                }.frame(width: 84, height: 54).accessibilityHidden(true)
                Text(format.rawValue).dockFont(.body, weight: .semibold)
                Text(format.dimensions).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            }.dockCard(padding: 8)
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel("Add \(format.rawValue) artboard, \(format.dimensions)")
    }
}
