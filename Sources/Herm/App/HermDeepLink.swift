import Foundation

enum HermDeepLink: Equatable {
    case session(id: String)
    case new(projectID: String, prompt: String)
    case kanban(id: String)
    case approvals

    enum ParseResult: Equatable {
        case ignored
        case invalid
        case route(HermDeepLink)
    }

    static func parse(_ url: URL) -> ParseResult {
        guard url.scheme?.lowercased() == "herm" else { return .ignored }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.user == nil, components.password == nil, components.port == nil,
            components.fragment == nil, let host = components.host?.lowercased()
        else { return .invalid }

        switch host {
        case "session", "kanban":
            guard components.percentEncodedQuery == nil,
                components.percentEncodedPath.hasPrefix("/"),
                let id = String(components.percentEncodedPath.dropFirst()).removingPercentEncoding,
                validID(id)
            else { return .invalid }
            return .route(host == "session" ? .session(id: id) : .kanban(id: id))
        case "new":
            guard components.percentEncodedPath.isEmpty, let query = components.percentEncodedQuery else {
                return .invalid
            }
            var values: [String: String] = [:]
            for item in query.split(separator: "&", omittingEmptySubsequences: false) {
                let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, let key = String(pair[0]).removingPercentEncoding,
                    let value = String(pair[1]).removingPercentEncoding,
                    key == "project" || key == "prompt", values[key] == nil
                else { return .invalid }
                values[key] = value
            }
            guard let project = values["project"], validID(project), let prompt = values["prompt"] else {
                return .invalid
            }
            return .route(.new(projectID: project, prompt: prompt))
        case "approvals":
            guard components.percentEncodedPath.isEmpty, components.percentEncodedQuery == nil else { return .invalid }
            return .route(.approvals)
        default:
            return .invalid
        }
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty
            && id.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
    }
}
