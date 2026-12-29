#if ATLAS_RENDER
    import SwiftUI

    // Standalone component fixture. Substitute system appearance for the app's theme service.
    extension Color {
        static var dockAccent: Color { .accentColor }
        static var dockCanvas: Color { Color(nsColor: .windowBackgroundColor) }
        static var dockPrimaryText: Color { .primary }
        static var dockSecondaryText: Color { .secondary }
    }

    extension PrimitiveButtonStyle where Self == PlainButtonStyle {
        static var dockHover: Self { .plain }
    }

    extension View {
        func dockCard(padding: CGFloat, isActive: Bool) -> some View {
            self.padding(padding).background(
                isActive ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @main
    struct AtlasRender {
        @MainActor static func main() throws {
            var board = ArtifactAtlas()
            let base = board.add(.chat, title: "Field guide", excerpt: "Decide how to group the survey results.")
            let fork = board.add(.chat, title: "By habitat", excerpt: "Organize observations by landscape.")
            let output = board.add(.output, title: "Wetlands", excerpt: "Interactive field notes · version 2")
            let quote = board.add(.quote, title: "Survey notes", excerpt: "Three species returned to the marsh.")
            let finding = board.add(
                .finding, title: "Signs of recovery", excerpt: "Compare the spring counts with last year’s survey.")
            let source = board.add(.source, title: "Spring census", excerpt: "Observation log · March to May")
            board.record(.citation, from: output, to: source)
            board.record(.fork, from: base, to: fork, detail: "Message #16")
            board.record(.output, from: fork, to: output)
            board.selection = [quote, finding]
            board.connect(.supports)
            try save(AtlasCanvas(board: .constant(board), pan: .constant(.zero)).frame(width: 936, height: 350), "map")
            for layout in AtlasLayout.allCases {
                let view = AtlasComparison(
                    layout: layout, fraction: 0.55,
                    pins: [AtlasPin(point: CGPoint(x: 0.77, y: 0.32), note: "Check label spacing")]
                ) {
                    sample("Marsh", values: [35, 48, 67])
                } second: {
                    sample("Marsh · revised", values: [42, 62, 86])
                } mark: { _ in
                }
                try save(view.frame(width: 760, height: 250).padding(20).background(Color.dockCanvas), layout.rawValue)
            }
        }

        @MainActor static func sample(_ title: String, values: [Int]) -> some View {
            VStack(alignment: .leading, spacing: 18) {
                Text(title).font(.headline)
                ForEach(values, id: \.self) { value in
                    HStack {
                        ProgressView(value: Double(value), total: 100).progressViewStyle(.linear)
                        Text("\(value)%").monospacedDigit()
                    }
                }
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.dockCanvas)
        }

        @MainActor static func save<V: View>(_ view: V, _ name: String) throws {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("artifact-map-\(name).png")
            try png.write(to: url)
            print(url.path, image.width, image.height)
        }
    }
#endif
