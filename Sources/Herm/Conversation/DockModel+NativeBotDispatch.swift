import Foundation

extension DockModel {
    func reconcileNativeBotDispatches() async {
        let generation = sessionResumeGeneration
        let client = sessionRPCClient as? HermesGateway
        let identity = client?.nativeIdentity
        func current() -> Bool {
            !Task.isCancelled && !hasShutDown && generation == sessionResumeGeneration
                && (identity.map { client?.isCurrentNativeIdentity($0) == true } ?? sessionRPCClient.nativeVerified)
        }
        var groups: [ProfileScopedID: [BotActivityRecord]] = [:]
        for records in botActivityBySessionID.values {
            for record in records where record.id.hasPrefix("bot-dispatch:") {
                guard record.processID != nil, record.state == .working || record.state == .queued else { continue }
                // Default-profile dispatches (and older records) carry no origin: route them to the attached scope.
                let profile = Self.normalizedProfileID(record.originProfileID ?? profileScopeID)
                let key = ProfileScopedID(profileID: profile, resourceID: record.originSessionID)
                groups[key, default: []].append(record)
            }
        }
        for (origin, pending) in groups {
            guard current() else { return }
            var params: [String: Any] = ["session_id": origin.resourceID]
            params["profile"] = origin.profileID
            guard
                let response = try? await sessionRPCClient.request(
                    HermesFeatureIDs.ID.processList.rawValue, params: params),
                let rows = response["processes"] as? [[String: Any]]
            else { continue }
            guard current() else { return }
            for record in pending {
                let matches = rows.filter { $0["session_id"] as? String == record.processID }
                guard matches.count == 1, let row = matches.first, row["status"] as? String == "exited",
                    let code = row["exit_code"] as? NSNumber, CFGetTypeID(code) != CFBooleanGetTypeID(),
                    let exit = Int(code.stringValue),
                    botActivityBySessionID[origin.resourceID]?.contains(record) == true
                else { continue }
                updateBotActivity(id: record.id, state: exit == 0 ? .completed : .failed, origin: origin)
            }
        }
    }
}
