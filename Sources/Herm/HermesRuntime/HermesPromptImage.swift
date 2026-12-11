import Foundation

enum HermesPromptImage {
    case staged
    case reference(path: String, mime: String)

    init(receipt: [String: Any], requiresReference: Bool) throws {
        guard receipt["attached"] as? Bool == true else {
            throw HermesGateway.GatewayError.imageAttachFailed(
                (receipt["message"] as? String) ?? "Hermes could not attach the image.")
        }
        // Canonical image.attach_bytes returns MIME and a cache path. Legacy uploads omit MIME
        // and are already staged for the session's next turn.
        if !requiresReference, receipt["mime"] == nil {
            self = .staged
            return
        }
        guard let mime = receipt["mime"] as? String,
            ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mime),
            let path = receipt["path"] as? String, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            path.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            throw HermesGateway.GatewayError.imageAttachFailed("Hermes did not return a usable image reference.")
        }
        self = .reference(path: path, mime: mime)
    }

    static func submissionFields(_ images: [Self], sendID: UUID) throws -> [String: Any] {
        let references = images.compactMap { image -> [String: String]? in
            guard case .reference(let path, let mime) = image else { return nil }
            return ["path": path, "mime": mime]
        }
        guard !references.isEmpty else { return [:] }
        guard references.count == images.count else {
            // An explicit list replaces any implicit staging. Don't submit half the attachments.
            throw HermesGateway.GatewayError.imageAttachFailed(
                "Hermes changed attachment formats while uploading. Retry the message with its images.")
        }
        return ["attachments": references, "submission_id": sendID.uuidString]
    }
}
