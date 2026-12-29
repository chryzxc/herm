import SwiftUI

struct BrowserStepSummary: View {
    let number: Int
    let note: String
    let viewport: String?
    let image: CGImage?
    let detached: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(.secondary.opacity(0.08))
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .accessibilityLabel("Screenshot for step \(number)")
                } else {
                    Label("No capture", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 106, height: 74).clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.25)) }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("\(number)").font(.caption.bold()).monospacedDigit().padding(.horizontal, 6).frame(
                        minWidth: 21, minHeight: 21
                    ).background(Color.dockAccent.opacity(0.18), in: Capsule())
                    Text(detached ? "Detached note" : (image == nil ? "Note" : "Capture")).fontWeight(.semibold)
                }.accessibilityElement(children: .ignore).accessibilityLabel(
                    "Step \(number)\(detached ? ", detached note" : "")")
                Text(verbatim: note).fixedSize(horizontal: false, vertical: true)
                if let viewport {
                    Text(verbatim: "Emulated · " + viewport).font(.caption).monospacedDigit().foregroundStyle(
                        .secondary)
                }
            }
            Spacer(minLength: 0)
        }.font(.system(size: 12))
    }
}
