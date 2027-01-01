import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Actions exposed by the composer attachment menu. The order is part of the
/// compact popover contract so keyboard users get a predictable traversal.
enum AttachmentPopoverAction: String, CaseIterable, Identifiable {
    case files
    case folder
    case captureWindow = "capture-window"
    case savedPrompts = "saved-prompts"
    case conversation = "conversation"
    case images
    case pasteImage = "paste-image"
    case promptSnippets = "prompt-snippets"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .files: "Files"
        case .savedPrompts: "Saved prompts"
        case .conversation: "Conversation excerpts"
        case .captureWindow: "Capture window"
        case .folder: "Folder"
        case .images: "Images"
        case .pasteImage: "Paste image"
        case .promptSnippets: "Prompt snippets"
        }
    }

    var icon: Ph {
        switch self {
        case .files: .file
        case .savedPrompts: .quotes
        case .conversation: .chatCircleText
        case .captureWindow: .image
        case .folder: .folder
        case .images: .image
        case .pasteImage: .clipboardText
        case .promptSnippets: .quotes
        }
    }
}

enum AttachmentPopoverFilePicker {
    case files
    case images
    case folder

    var allowedContentTypes: [UTType] {
        switch self {
        case .files: [.data]
        case .images: [.png, .jpeg, .image, .pdf]
        case .folder: [.folder]
        }
    }

    var allowsMultipleSelection: Bool { self != .folder }
}

struct AttachmentPromptSnippet: Equatable, Identifiable {
    let label: String
    let text: String

    var id: String { label }
}

enum AttachmentPopoverPresentation {
    static let promptSnippets = [
        AttachmentPromptSnippet(label: "Summarize", text: "Summarize this attachment."),
        AttachmentPromptSnippet(label: "Extract action items", text: "Extract the action items from this attachment."),
        AttachmentPromptSnippet(
            label: "Review this", text: "Review this attachment and call out anything that needs attention."),
    ]

    static func insertingPath(_ url: URL, into draft: String) -> String {
        insertingSnippet(url.path, into: draft)
    }

    static func insertingSnippet(_ snippet: String, into draft: String) -> String {
        draft.isEmpty ? snippet : "\(draft)\n\(snippet)"
    }

    static func importerErrorMessage(_ error: Error) -> String? {
        let nsError = error as NSError
        guard nsError.code != NSUserCancelledError else { return nil }
        return "Could not choose attachments: \(error.localizedDescription)"
    }
}

enum AttachmentPopoverFileSelection {
    private static let imageExtensions = Set(["png", "jpg", "jpeg", "gif", "heic", "webp"])

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    static func process(
        _ urls: [URL],
        stageImage: (URL) -> Void,
        stagePDF: (URL) -> Void,
        stageFile: (URL) -> Void,
        clearErrors: () -> Void = {}
    ) {
        clearErrors()
        for url in urls {
            let pathExtension = url.pathExtension.lowercased()
            if pathExtension == "pdf" {
                stagePDF(url)
            } else if imageExtensions.contains(pathExtension) {
                stageImage(url)
            } else {
                stageFile(url)
            }
        }
    }
}

struct AttachmentPopover: View {
    let pasteImageAvailable: Bool
    let onSelect: (AttachmentPopoverAction) -> Void
    let onSelectSnippet: (String) -> Void
    /// Group rooms offer only the actions their gateway supports.
    var actions = AttachmentPopoverAction.allCases
    var fileActionTitle: String = AttachmentPopoverAction.files.title
    /// Nil where workflows are unavailable, such as group rooms.
    var workflows: ChatWorkflowMenu?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Attach or insert")
                .dockFont(.compactStatus, weight: .semibold)
                .foregroundStyle(Color.dockMetadataText)
                .accessibilityAddTraits(.isHeader)
                .dockPadding(.horizontal, DockSpacing.control)
                .dockPadding(.vertical, DockSpacing.tight)

            ForEach(actions) { action in
                if action == .promptSnippets {
                    snippetsRow
                } else {
                    actionRow(action)
                }
            }
            workflows
        }
        .environment(\.dockMenuDepth, 1)
        .dockPadding(DockSpacing.tight)
        .frame(width: 250)
        .dockMenuSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Attachment actions")
    }

    private func actionRow(_ action: AttachmentPopoverAction) -> some View {
        let unavailable = (action == .pasteImage && !pasteImageAvailable)
        let title = action == .files ? fileActionTitle : action.title
        return Button {
            onSelect(action)
        } label: {
            HStack(spacing: DockSpacing.control) {
                DockIcon(action.icon, size: 14, color: .dockSecondaryText).frame(width: 16)
                Text(title)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(DockMenuRowStyle())
        .disabled(unavailable)
        .help(action == .folder ? "Insert a folder path into the message" : title)
        .accessibilityLabel(unavailable ? "\(title), unavailable" : title)
    }

    private var snippetsRow: some View {
        DockMenu {
            ForEach(AttachmentPopoverPresentation.promptSnippets) { snippet in
                Button(snippet.label, icon: .textT) { onSelectSnippet(snippet.text) }
            }
        } label: {
            AttachmentSubmenuLabel(
                title: AttachmentPopoverAction.promptSnippets.title, icon: AttachmentPopoverAction.promptSnippets.icon)
        }
        .accessibilityLabel("Prompt snippets")
    }
}

/// A row that opens a submenu beside the attachment menu; `DockMenu` adds the caret.
struct AttachmentSubmenuLabel: View {
    let title: String
    let icon: Ph

    var body: some View {
        HStack(spacing: DockSpacing.control) {
            DockIcon(icon, size: 14, color: .dockSecondaryText).frame(width: 16)
            Text(title)
        }
    }
}
