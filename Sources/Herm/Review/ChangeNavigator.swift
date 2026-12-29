import SwiftUI

struct ChangeNavigator: View {
    let files: [String]
    let volumes: [ChangeVolume]
    @Binding var selected: String?

    var body: some View {
        let counts = Dictionary(volumes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        VStack(alignment: .leading, spacing: 0) {
            if volumes.contains(where: { $0.weight > 0 }) {
                HStack {
                    Text("Loaded changes").fontWeight(.semibold)
                    Spacer(minLength: 4)
                    totals(volumes.reduce(0) { $0 + $1.added }, volumes.reduce(0) { $0 + $1.removed })
                }.padding(.horizontal, 12).padding(.top, 10)
                ChangeTreemap(files: volumes, addition: .dockSuccess, deletion: .dockDestructive, selection: selected) {
                    selected = $0
                }
                .frame(minHeight: 84, idealHeight: 176, maxHeight: 220)
                .padding(8)
                Divider()
            }
            ScrollViewReader { proxy in
                List(files, id: \.self, selection: $selected) { file in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: (file as NSString).lastPathComponent).fontWeight(.medium)
                            let parent = (file as NSString).deletingLastPathComponent
                            if !parent.isEmpty {
                                Text(verbatim: parent).font(.caption).foregroundStyle(Color.dockSecondaryText)
                            }
                        }.lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 2)
                        if let volume = counts[file] {
                            if volume.binary {
                                Text("Binary").font(.caption).foregroundStyle(Color.dockSecondaryText)
                            } else if volume.weight > 0 {
                                totals(volume.added, volume.removed)
                            }
                        }
                    }.tag(file).help(file)
                }
                .listStyle(.sidebar).scrollContentBackground(.hidden)
                .onChange(of: selected, initial: true) { _, value in
                    if let value { proxy.scrollTo(value) }
                }
            }.frame(minHeight: 96)
        }.font(.system(size: 12)).foregroundStyle(Color.dockPrimaryText).background(Color.dockCanvas)
    }

    private func totals(_ added: Int, _ removed: Int) -> some View {
        HStack(spacing: 5) {
            Text("+\(added)").foregroundStyle(Color.dockSuccess)
            Text("−\(removed)").foregroundStyle(Color.dockDestructive)
        }.font(.caption).monospacedDigit().fixedSize()
            .accessibilityElement(children: .ignore).accessibilityLabel("\(added) additions, \(removed) deletions")
    }
}
