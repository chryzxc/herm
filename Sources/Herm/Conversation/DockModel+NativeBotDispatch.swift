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
                guard let profile = record.originProfileID, !profile.isEmpty, record.processID != nil,
                    record.state == .working || record.state == .queued
                else { continue }
                let key = ProfileScopedID(profileID: profile, resourceID: record.originSessionID)
                groups[key, default: []].append(record)
            }
        }
        for (origin, pending) in groups {
            guard current(), let profile = origin.profileID else { return }
            guard
                let response = try? await sessionRPCClient.request(
                    "process.list", params: ["session_id": origin.resourceID, "profile": profile]),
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
