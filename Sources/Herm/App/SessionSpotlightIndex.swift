import Combine
import CoreSpotlight
import Foundation

/// Optional Spotlight entries for sessions (title and a short preview). Off by default: previews leave the app.
@MainActor
final class SessionSpotlightIndex {
    static let enabledKey = "herm.spotlightSessions.v1"
    static let domain = "dev.herm.sessions.v2"
    private static let legacyDomain = "dev.herm.sessions"
    private static let maxPreview = 160

    private let model: DockModel
    private var observers = Set<AnyCancellable>()
    private var peers: [SecondaryGatewayWorkspace] = []
    private var peerObservers = Set<AnyCancellable>()
    private let changes = PassthroughSubject<Void, Never>()
    private var indexed: [String: HermesSession] = [:]
    private var cleared = false

    init(model: DockModel, gateways: GatewayWorkspaces = .shared) {
        self.model = model
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [Self.legacyDomain])
        let enabledKey = Self.enabledKey
        let preference = HermPreferenceChanges.publisher { $0.bool(forKey: enabledKey) }
        changes.merge(with: model.$sessions.map { _ in () }, preference)
            .debounce(for: .seconds(3), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.sync() }
            .store(in: &observers)
        gateways.$workspaces.sink { [weak self] peers in
            guard let self else { return }
            self.peers = peers
            peerObservers.removeAll()
            for peer in peers {
                peer.activityChanges.sink { [weak self] in self?.changes.send() }.store(in: &peerObservers)
            }
            changes.send()
        }.store(in: &observers)
    }

    /// Legacy entries are still readable. New entries capture the actual gateway, even if it is main today.
    static func identifier(for session: HermesSession, gatewayID: String? = nil) -> String {
        let legacy = "\(session.profileID ?? "")|\(session.id)"
        guard let gatewayID else { return legacy }
        return "@gateway|\(Data(gatewayID.utf8).base64EncodedString())|\(legacy)"
    }

    static func destination(from identifier: String) -> QuickDestination? {
        var owner = identifier
        var gatewayID: String?
        if identifier.hasPrefix("@gateway|") {
            let parts = identifier.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let data = Data(base64Encoded: String(parts[1])),
                let gateway = String(data: data, encoding: .utf8), !gateway.isEmpty
            else { return nil }
            gatewayID = gateway
            owner = String(parts[2])
        }
        let sessionParts = owner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard let sessionID = sessionParts.last, !sessionID.isEmpty else { return nil }
        let profile = sessionParts.count == 2 && !sessionParts[0].isEmpty ? String(sessionParts[0]) : nil
        return QuickDestination(profileID: profile, sessionID: String(sessionID), gatewayID: gatewayID)
    }

    static func sessionID(from identifier: String) -> String {
        destination(from: identifier)?.sessionID ?? identifier
    }

    static func item(for session: HermesSession, gatewayID: String? = nil) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .content)
        attributes.title = session.displayTitle
        attributes.contentDescription = session.displayPreview.map { String($0.prefix(maxPreview)) }
        attributes.contentModificationDate = session.lastUpdatedAt
        return CSSearchableItem(
            uniqueIdentifier: identifier(for: session, gatewayID: gatewayID), domainIdentifier: domain,
            attributeSet: attributes)
    }

    private func sync() {
        let index = CSSearchableIndex.default()
        guard UserDefaults.standard.bool(forKey: Self.enabledKey) else {
            // Turning the setting off removes everything Herm put in Spotlight.
            if !cleared {
                index.deleteSearchableItems(withDomainIdentifiers: [Self.domain])
                cleared = true
            }
            indexed = [:]
            return
        }
        cleared = false
        var next: [String: HermesSession] = [:]
        var updates: [CSSearchableItem] = []
        let sources = [(model.gatewaySettings.id, model.sessions)] + peers.map { ($0.id, $0.sessions) }
        for (gatewayID, sessions) in sources {
            for session in sessions where !session.isHidden {
                let id = Self.identifier(for: session, gatewayID: gatewayID)
                next[id] = session
                if let old = indexed[id], old.title == session.title, old.preview == session.preview,
                    old.lastUpdatedAt == session.lastUpdatedAt
                {
                    continue
                }
                updates.append(Self.item(for: session, gatewayID: gatewayID))
            }
        }
        let stale = Set(indexed.keys).subtracting(next.keys)
        if !stale.isEmpty { index.deleteSearchableItems(withIdentifiers: Array(stale)) }
        if !updates.isEmpty { index.indexSearchableItems(updates) }
        indexed = next
    }
}
