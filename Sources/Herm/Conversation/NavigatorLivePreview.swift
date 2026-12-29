import Combine
import SwiftUI

/// Keep observation inside the visible thumbnail, never in the search results or history list.
struct NavigatorLivePreview: View {
    let model: DockModel
    let key: NavigatorLayout.Key
    private struct Snapshot: Equatable {
        let count: Int
        let turns: [Bool]
    }

    @State private var snapshot: Snapshot?

    init?(_ model: DockModel?, for key: NavigatorLayout.Key?) {
        guard let model, let key, model.secondaryGatewaySettings?.id == key.gateway,
            model.navigationSessionID == key.session, (model.sessionProfileID ?? "default") == key.profile
        else { return nil }
        self.model = model
        self.key = key
    }

    var body: some View {
        Group {
            if let snapshot {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) {
                        NavigatorTurns(turns: snapshot.turns).frame(minWidth: 156)
                        Divider()
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(snapshot.count) loaded").monospacedDigit().fontWeight(.medium)
                            Text(InspectorMiniature.timeline(snapshot.turns).description)
                                .foregroundStyle(Color.dockSecondaryText)
                        }.font(.system(size: 11)).fixedSize()
                    }
                    NavigatorTurns(turns: snapshot.turns)
                }
            } else {
                DockIconLabel("Preview hidden", icon: .eyeSlash).font(.caption)
            }
        }
        .onReceive(
            Publishers.CombineLatest4(
                model.$messages, model.$sessionStorageID, model.$sessionID, model.$sessionProfileID
            )
            .map { messages, storage, session, profile -> Snapshot? in
                guard (storage ?? session) == key.session, (profile ?? "default") == key.profile else { return nil }
                return Snapshot(count: messages.count, turns: messages.suffix(8).map { $0.role == .user })
            }.removeDuplicates()
        ) { if snapshot != $0 { snapshot = $0 } }
    }
}
