import SwiftUI

struct RepositoryClusterTree: View {
    let files: [String]
    let selected: String
    let map: RepositoryUniverseMap
    let statuses: [String: String]?
    let size: CGSize
    let select: (String) -> Void
    let openFolder: (String) -> Void

    private var left: CGFloat { size.width * 0.28 }
    private var right: CGFloat { size.width * 0.84 }
    private var row: CGFloat { min(64, size.height / CGFloat(max(1, files.count))) }

    private func y(_ i: Int) -> CGFloat {
        (size.height - row * CGFloat(files.count)) / 2 + (CGFloat(i) + 0.5) * row
    }

    var body: some View {
        let folders = Dictionary(grouping: files.indices) { (files[$0] as NSString).deletingLastPathComponent }
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for indices in folders.values {
                    let center = midpoint(indices)
                    for i in indices {
                        let active = files[i] == selected
                        var path = Path()
                        path.move(to: CGPoint(x: left - 16, y: center))
                        path.addCurve(
                            to: CGPoint(x: left + 24, y: y(i)), control1: CGPoint(x: left + 4, y: center),
                            control2: CGPoint(x: left + 4, y: y(i)))
                        context.stroke(
                            path, with: .color(active ? Color.dockAccent : Color.dockSecondaryText.opacity(0.45)),
                            lineWidth: active ? 2 : 1)
                    }
                }
                for i in files.indices {
                    for j in files.indices where map.imports[files[i]]?.contains(files[j]) == true {
                        let active = files[i] == selected || files[j] == selected
                        let bend = right + min(size.width * 0.18, 24 + abs(y(i) - y(j)) * 0.35)
                        var arc = Path()
                        arc.move(to: CGPoint(x: right, y: y(i)))
                        arc.addCurve(
                            to: CGPoint(x: right, y: y(j)), control1: CGPoint(x: bend, y: y(i)),
                            control2: CGPoint(x: bend, y: y(j)))
                        arc.addLine(to: CGPoint(x: right + 5, y: y(j) - 3))
                        arc.move(to: CGPoint(x: right, y: y(j)))
                        arc.addLine(to: CGPoint(x: right + 5, y: y(j) + 3))
                        context.stroke(
                            arc, with: .color(Color.dockInfo.opacity(active ? 1 : 0.32)), lineWidth: active ? 2 : 1)
                    }
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            ForEach(folders.keys.sorted(), id: \.self) { folder in
                let name = folder.isEmpty ? "Root" : folder
                Button {
                    openFolder(folder)
                } label: {
                    Label(name, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.dockLink).help("Show files in \(name)")
                    .frame(width: max(1, left - 24), alignment: .trailing)
                    .position(x: (left - 24) / 2, y: midpoint(folders[folder] ?? []))
            }
            ForEach(files.indices, id: \.self) { i in
                fileButton(files[i]).position(x: (left + 24 + right) / 2, y: y(i))
            }
        }
    }

    private func midpoint(_ indices: [Int]) -> CGFloat {
        (y(indices.first ?? 0) + y(indices.last ?? 0)) / 2
    }

    private func fileButton(_ file: String) -> some View {
        let active = selected == file
        let workers = map.workers[file]?.count ?? 0
        let status = statuses?[file]
        let description = [file, status, workers > 0 ? "\(workers) reported workers" : nil].compactMap { $0 }.joined(
            separator: ", ")
        return Button {
            select(file)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: active ? "doc.fill" : "doc").foregroundStyle(Color.dockAccent)
                Text((file as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .fontWeight(active ? .semibold : .regular)
                Spacer(minLength: 0)
                if let status {
                    if size.width > 490 {
                        Text(status).font(.system(size: 11)).lineLimit(1).foregroundStyle(Color.dockWarning)
                    } else {
                        Image(systemName: "pencil").foregroundStyle(Color.dockWarning)
                    }
                }
                if workers > 0 {
                    Label("\(workers)", systemImage: "person.2.fill").foregroundStyle(Color.dockReview).fixedSize()
                }
            }.padding(.horizontal, 6).frame(width: max(1, right - left - 24), height: 28)
                .background(active ? Color.dockAccentMuted : Color.clear).contentShape(Rectangle())
        }.buttonStyle(.dockHover).accessibilityLabel(description).help(description)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}
