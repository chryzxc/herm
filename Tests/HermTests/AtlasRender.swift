#if ATLAS_RENDER
    import SwiftUI

    // Standalone component fixture. Substitute system appearance for the app's theme service.
    extension Color {
        static var dockBorder: Color { .secondary.opacity(0.3) }
        static var dockAccent: Color { .accentColor }
        static var dockCanvas: Color { Color(nsColor: .windowBackgroundColor) }
        static var dockPrimaryText: Color { .primary }
        static var dockSecondaryText: Color { .secondary }
    }

    extension PrimitiveButtonStyle where Self == PlainButtonStyle {
        static var dockHover: Self { .plain }
        static var dockLink: Self { .plain }
    }

    extension PrimitiveButtonStyle where Self == BorderedButtonStyle {
        static var dockSecondary: Self { .bordered }
    }

    extension PrimitiveButtonStyle where Self == BorderedProminentButtonStyle {
        static var dockPrimary: Self { .borderedProminent }
    }

    extension TextFieldStyle where Self == RoundedBorderTextFieldStyle {
        static var dockGlass: Self { .roundedBorder }
    }

    extension Animation {
        static func dockEase(duration: TimeInterval) -> Animation { .easeInOut(duration: duration) }
    }

    struct DockTabBar<Option: Hashable>: View {
        let options: [Option]
        @Binding var selection: Option
        let title: (Option) -> String
        var body: some View {
            HStack {
                ForEach(options, id: \.self) { option in
                    Text(title(option)).fontWeight(option == selection ? .semibold : .regular)
                }
            }
        }
    }

    struct DockIconButton: View {
        enum Icon: String {
            case minus
            case plus
            case crosshair = "scope"
            case mapTrifold = "map"
            case arrowsOutSimple = "arrow.up.left.and.arrow.down.right"
            case notePencil = "square.and.pencil"
        }

        let icon: Icon
        let label: String
        var isOn: Bool?
        let action: () -> Void
        var body: some View { Image(systemName: icon.rawValue).frame(width: 28, height: 28) }
    }

    struct DockFloatingToolbar<Content: View>: View {
        @ViewBuilder let content: () -> Content
        var body: some View { HStack(spacing: 2, content: content).padding(4).dockHUDPanel() }
    }

    struct DockToolDivider: View {
        var body: some View { Divider().frame(height: 16) }
    }

    extension View {
        func dockToolInset() -> some View { padding(.horizontal, 4) }
        func dockHUDPanel() -> some View {
            background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        }

        func dockCard(padding: CGFloat, isActive: Bool) -> some View {
            self.padding(padding).background(
                isActive ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @main
    struct AtlasRender {
        @MainActor static func main() throws {
            _ = NSApplication.shared
            var board = ArtifactAtlas()
            let base = board.add(.chat, title: "Field guide", excerpt: "Decide how to group the survey results.")
            let fork = board.add(
                .chat, title: "By habitat", excerpt: "Organize observations by landscape.", beside: base)
            let output = board.add(
                .output, title: "Wetlands", excerpt: "Interactive field notes · version 2", beside: fork)
            let quote = board.add(.chat, title: "By season", excerpt: "Compare spring and fall counts.", beside: base)
            let finding = board.add(
                .answer, title: "Signs of recovery", excerpt: "Three species returned to the marsh.", beside: quote)
            board.record(.fork, from: base, to: quote, detail: "Message #12")
            board.record(.reply, from: quote, to: finding)
            board.record(.fork, from: base, to: fork, detail: "Message #16")
            board.record(.output, from: fork, to: output)
            board.updateAnnotation("Label the nesting areas before review.", for: output)
            board.selection = [output]
            for scheme in [ColorScheme.light, .dark] {
                let name = scheme == .light ? "light" : "dark"
                let view = AtlasCanvas(
                    board: .constant(board), camera: .constant(nil), hasChats: true, add: {}, shelf: {},
                    preview: { _ in }, thumbnail: { _ in Image(systemName: "doc.richtext").font(.title) })
                let workspace = VStack(spacing: 0) {
                    AtlasHeader(
                        page: .constant(.map), project: .constant(""), projects: ["Field guide"], count: 1,
                        clear: {}, draft: {})
                    Divider()
                    HStack(alignment: .top, spacing: 0) {
                        view
                        Divider()
                        AtlasSelection(board: .constant(board), card: board.selected[0], preview: {})
                            .padding(12).frame(width: 284)
                    }
                }.padding(.top, 8).frame(width: 1240, height: 620).background(Color.dockCanvas)
                try save(workspace.environment(\.colorScheme, scheme), "map-\(name)")
                try save(view.frame(width: 340, height: 480).environment(\.colorScheme, scheme), "narrow-\(name)")
                let empty = AtlasCanvas(
                    board: .constant(ArtifactAtlas()), camera: .constant(nil), hasChats: true,
                    add: {}, shelf: {}, preview: { _ in }, thumbnail: { _ in EmptyView() })
                try save(empty.frame(width: 420, height: 340).environment(\.colorScheme, scheme), "empty-\(name)")
                try save(artifacts.environment(\.colorScheme, scheme), "canvas-\(name)")
            }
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

        @MainActor static var artifacts: some View {
            var board = ArtifactAtlas()
            let origin = board.add(.chat, title: "Walking guide", excerpt: "Prepare the spring visitor guide.")
            let draft = board.add(.output, title: "Marsh trail", excerpt: "Boardwalk to the bird hide", beside: origin)
            let map = board.add(.output, title: "Trail map", excerpt: "North loop and accessible entry", beside: origin)
            board.record(.output, from: origin, to: draft)
            board.record(.output, from: origin, to: map)
            if let center = board.card(map)?.center {
                board.move(map, by: CGSize(width: 520 - center.x, height: 230 - center.y), scale: 1)
            }
            board.selection = [draft, map]
            board.updateAnnotation("Mark the accessible entrance.", for: map)
            _ = board.annotate("Review together before printing")
            return HStack(alignment: .top, spacing: 0) {
                AtlasCanvas(
                    board: .constant(board), camera: .constant(nil), hasChats: true, add: {}, shelf: {},
                    preview: { _ in },
                    thumbnail: { id in
                        if id == map {
                            Image(systemName: "map.fill").font(.largeTitle).foregroundStyle(Color.dockAccent)
                        } else {
                            Image(systemName: "doc.text").font(.title)
                        }
                    })
                Divider()
                AtlasSelection(board: .constant(board), card: board.selected[1], preview: {})
                    .padding(12).frame(width: 284)
            }.frame(width: 1020, height: 680).background(Color.dockCanvas)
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
            let hosting = NSHostingView(rootView: view)
            hosting.setFrameSize(hosting.fittingSize)
            let window = NSWindow(
                contentRect: hosting.bounds, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: name.hasSuffix("dark") ? .darkAqua : .aqua)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            guard let image = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            hosting.cacheDisplay(in: hosting.bounds, to: image)
            guard let png = image.representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("artifact-map-\(name).png")
            try png.write(to: url)
            print(url.path, image.pixelsWide, image.pixelsHigh)
        }
    }
#endif
