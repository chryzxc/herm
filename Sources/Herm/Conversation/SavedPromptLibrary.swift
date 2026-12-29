import AppKit
import SwiftUI

/// User-authored drafts share the existing durable attachment/recovery store.
struct SavedPromptLibrary: View {
    @ObservedObject var model: DockModel
    @ObservedObject private var store = QuickDraftStore.shared
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    private var prompts: [QuickDraftRecord] {
        store.savedPrompts(for: model.profileScopeID)
    }
    var body: some View {
        DockModal(title: "Saved prompts", width: nil) {
            HStack {
                TextField("Name for current draft", text: $name).textFieldStyle(.dockGlass)
                Button("Save current draft") { save() }.buttonStyle(.dockPrimary)
                    .disabled(
                        saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || (model.draft.isEmpty && model.pendingImages.isEmpty && model.pendingPDFURLs.isEmpty
                                && model.attachedContexts.isEmpty)
                    )
            }
            ScrollView {
                ForEach(prompts) { record in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(record.savedName ?? "Prompt").dockFont(.body, weight: .semibold)
                            Spacer()
                            Button("Copy link") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(LocalPromptLink(id: record.id).value, forType: .string)
                            }.buttonStyle(.dockSecondary).help("Paste into a Herm composer to preview the text")
                            Button("Restore") { restore(record) }.buttonStyle(.dockCompact)
                            Button("Delete") {
                                store.remove(record)
                                store.flush()
                            }.buttonStyle(.dockCompact)
                        }
                        Text(
                            (record.contexts ?? []).reduce(record.text) { value, context in
                                context.inlineToken.map {
                                    value.replacingOccurrences(of: $0, with: "[" + context.title + "]")
                                } ?? value
                            }
                        ).dockFont(.body).foregroundStyle(Color.dockSecondaryText).lineLimit(3)
                        Divider().overlay(Color.dockBorderLight)
                    }.dockPadding(.vertical, 8)
                }
                if prompts.isEmpty {
                    Text("Save a draft to reuse its text and attachments later.").dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText)
                }
            }
            if let error { Text(error).dockFont(.body).foregroundStyle(Color.dockWarning) }
        } footer: {
            Spacer()
            Button("Close") { dismiss() }.buttonStyle(.dockSecondary)
        }.dockFont(.body).foregroundStyle(Color.dockPrimaryText).frame(width: 560, height: 440)
            .interactiveDismissDisabled(saving).disabled(saving)
    }
    private func save() {
        let text = model.draft
        let images = model.pendingImages
        let pdfs = model.pendingPDFURLs
        let contexts = model.attachedContexts
        let profile = model.profileScopeID
        let savedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true
        Task { @MainActor in
            defer { saving = false }
            var record = QuickDraftRecord(destination: QuickDestination(profileID: profile), text: text)
            do {
                record.savedName = savedName
                for image in images {
                    try await image.waitForStaging()
                    let png = try await AttachmentPayload.savedPNG(at: image.fileURL)
                    record.files.append(try await store.pasteImage(png))
                }
                for pdf in pdfs { record.files.append(try await QuickDraftFile.capture(pdf)) }
                for context in contexts {
                    if let url = context.attachmentURL { record.files.append(try await QuickDraftFile.capture(url)) }
                }
                try Task.checkCancellation()
                guard model.profileScopeID == profile else { throw CancellationError() }
                let originalIDs = images.map(\.id)
                let savedIDs = record.files.filter { $0.kind == .image }.map(\.id)
                record.contexts = contexts.map { $0.rebindingBrowserImages(from: originalIDs, to: savedIDs) }
                store.save(record)
                store.flush()
                if let error = store.error {
                    throw QuickDraftError.message(error)
                }
                name = ""
                error = nil
            } catch {
                store.remove(record)
                self.error = DockModel.safeUserDiagnostic(error.localizedDescription)
            }
        }
    }
    private func restore(_ record: QuickDraftRecord) {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await model.restoreSavedPrompt(record)
                dismiss()
            } catch { self.error = DockModel.safeUserDiagnostic(error.localizedDescription) }
        }
    }
}

struct LocalPromptPreview: View {
    let model: DockModel
    let link: LocalPromptLink
    @ObservedObject private var store = QuickDraftStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let owner = model.composerDraftKey
        VStack(alignment: .leading, spacing: 8) {
            Text("Insert into \(model.currentSessionTitle ?? "New chat") · \(model.profileScopeID ?? "default")")
                .dockFont(.body, weight: .medium)
            if let record = store.savedPrompts(for: model.profileScopeID).first(where: { $0.id == link.id }) {
                let text = (record.contexts ?? []).reduce(record.text) { value, context in
                    context.inlineToken.map { value.replacingOccurrences(of: $0, with: "[" + context.title + "]") } ?? value
                }
                ScrollView { Text(verbatim: text).textSelection(.enabled) }.frame(maxHeight: 220)
                Text("Text only. Files and context stay detached.").dockFont(.metadata)
                Button("Insert editable text") {
                    guard owner == model.composerDraftKey,
                        store.savedPrompts(for: model.profileScopeID).contains(record) else { return }
                    model.draft += (model.draft.isEmpty ? "" : "\n\n") + text
                    dismiss()
                    model.requestComposerFocus()
                }.buttonStyle(.dockPrimary).disabled(text.isEmpty)
            } else {
                Text("This saved prompt isn’t available in this profile.")
            }
            Button("Cancel") { dismiss() }.buttonStyle(.dockSecondary)
        }.frame(width: 340).padding().dockMenuSurface()
    }
}

extension DockModel {
    func restoreSavedPrompt(_ record: QuickDraftRecord, isCurrent: () -> Bool = { true }) async throws {
        let owner = composerDraftKey
        let generation = sessionResumeGeneration
        let originalText = draft
        guard record.destination.profileID == profileScopeID else { throw CancellationError() }
        var images: [(NSImage, Data)] = []
        var pdfs: [URL] = []
        for file in record.files {
            try Task.checkCancellation()
            let url = try await Task.detached(priority: .userInitiated) { try file.url() }.value
            if file.kind == .image {
                let png = try await AttachmentPayload.savedPNG(at: url)
                guard let image = NSImage(data: png) else {
                    throw QuickDraftError.message("A saved image is unavailable. Select it again.")
                }
                images.append((image, png))
            } else if file.kind == .pdf {
                pdfs.append(url)
            }
        }
        try Task.checkCancellation()
        guard isCurrent(), owner == composerDraftKey, generation == sessionResumeGeneration,
            record.destination.profileID == profileScopeID, originalText == draft
        else { throw CancellationError() }
        let firstImage = pendingImages.count
        for (image, png) in images { stageImage(image, pngData: png) }
        for pdf in pdfs {
            let access = pdf.startAccessingSecurityScopedResource()
            defer { if access { pdf.stopAccessingSecurityScopedResource() } }
            stagePDFFile(at: pdf)
        }
        let savedIDs = record.files.filter { $0.kind == .image }.map(\.id)
        let restoredIDs = pendingImages.dropFirst(firstImage).map(\.id)
        restoreCapturedText(
            record.text,
            contexts: record.contexts?.map { $0.rebindingBrowserImages(from: savedIDs, to: restoredIDs) }
                ?? record.sources.map { ChatContext(id: UUID().uuidString, title: "Saved context", body: $0) })
    }
}
