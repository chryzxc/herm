import AppKit
import SwiftUI

/// User-authored drafts share the existing durable attachment/recovery store.
struct SavedPromptLibrary: View {
    @ObservedObject var model: DockModel
    @ObservedObject private var store = QuickDraftStore.shared
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false
    @State private var planning = false
    @State private var playground = false
    @State private var plan = BranchPlan()
    @State private var planError: String?
    @State private var deleting: QuickDraftRecord?
    @DockChromeTheme private var theme
    @Environment(\.dismiss) private var dismiss
    private var prompts: [QuickDraftRecord] {
        store.savedPrompts(for: model.profileScopeID)
    }
    var body: some View {
        DockModal(title: "Saved prompts", width: nil, contentPadding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: DockSpacing.control) {
                    TextField(hasDraft ? "Name this draft" : "Write a message first to save it here", text: $name)
                        .textFieldStyle(.dockGlass)
                        .disabled(!hasDraft)
                        .onSubmit { if canSave { save() } }
                    Button("Save draft") { save() }.buttonStyle(.dockPrimary).disabled(!canSave)
                }
                .dockPadding(.horizontal, DockSpacing.page)
                .dockPadding(.vertical, DockSpacing.section)
                if let error {
                    ModalNote(text: error, icon: .warning, tone: .dockWarning)
                        .dockPadding(.horizontal, DockSpacing.page)
                        .dockPadding(.bottom, DockSpacing.control)
                }
                Color.dockBorderLight.frame(height: DockLayout.hairline)
                if prompts.isEmpty {
                    DockEmptyState(
                        title: "No saved prompts", detail: "Save a draft to reuse its text and attachments later.",
                        icon: .bookmark
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(prompts) { row($0) }
                        }
                        // With the row's own inset this lines text up with the sheet title.
                        .dockPadding(DockSpacing.control)
                    }
                }
            }
        } footer: {
            DockMenu(outlined: true) {
                Button("Goal tree") { startPlan(decision: false) }
                Button("Decision tree") { startPlan(decision: true) }
            } label: {
                DockMenuLabel("New plan")
            }
            Button("Prompt playground") { playground = true }.buttonStyle(.dockSecondary)
            Spacer()
        }.dockFont(.body).foregroundStyle(Color.dockPrimaryText).frame(width: 560, height: 440)
            .interactiveDismissDisabled(saving).disabled(saving)
            .dockConfirmation(
                "Delete “\(deleting?.savedName ?? "Prompt")”?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                presenting: deleting
            ) { record in
                Button("Delete", role: .destructive) {
                    store.remove(record)
                    store.flush()
                }
                Button("Cancel", role: .cancel) { deleting = nil }
            } message: { _ in
                Text("Removes the saved text and its attachments. Links to this prompt stop working.")
            }
            .dockSheet(isPresented: $playground) {
                DockModal(
                    title: "Prompt playground", subtitle: "Text only. No attachments, model changes or new runs.",
                    width: 680
                ) {
                    ScrollView {
                        PromptPlayground(templates: textTemplates, runs: PromptRun.recorded(model.messages))
                            .textFieldStyle(.dockGlass).dockPadding(4)
                            .id(model.composerDraftKey)
                    }.frame(height: 400)
                } footer: {
                    Spacer()
                    Button("Close") { playground = false }.buttonStyle(.dockSecondary)
                }
            }
            .onChange(of: model.composerDraftKey) { playground = false }
            .dockSheet(isPresented: $planning) {
                DockModal(title: plan.decision ? "Decision tree" : "Goal tree", width: 560) {
                    ScrollView {
                        BranchPlanEditor(plan: $plan).buttonStyle(.dockSecondary).textFieldStyle(.dockGlass)
                            .dockPadding(4)
                    }.frame(height: 396)
                    if let planError { Text(planError).foregroundStyle(Color.dockWarning) }
                } footer: {
                    Button("Cancel") { planning = false }.buttonStyle(.dockSecondary)
                    Spacer()
                    Button("Save draft plan") { savePlan() }.buttonStyle(.dockPrimary)
                        .disabled(plan.markdown == nil)
                }
            }
            .onChange(of: model.profileScopeID) {
                planning = false
                playground = false
                plan = BranchPlan()
            }
    }

    private var hasDraft: Bool {
        !model.draft.isEmpty || !model.pendingImages.isEmpty || !model.pendingPDFURLs.isEmpty
            || !model.attachedContexts.isEmpty
    }

    private var canSave: Bool {
        hasDraft && !saving && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func row(_ record: QuickDraftRecord) -> some View {
        let title = record.savedName ?? "Prompt"
        let text = record.readableText
        return HStack(spacing: DockSpacing.group) {
            VStack(alignment: .leading, spacing: DockSpacing.micro) {
                HStack(spacing: DockSpacing.tight) {
                    Text(title).dockFont(.body, weight: .semibold).lineLimit(1)
                    if !record.files.isEmpty {
                        Text(record.files.count == 1 ? "1 file" : "\(record.files.count) files").fixedSize().dockPill()
                    }
                }
                if !text.isEmpty {
                    Text(text).foregroundStyle(Color.dockSecondaryText).lineLimit(2).help(text)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Restore") { restore(record) }
                .buttonStyle(.dockSecondary)
                .help("Put this prompt in the composer without sending it")
                .accessibilityLabel("Restore \(title)")
            DockMenu {
                Button("Copy link", icon: .link) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(LocalPromptLink(id: record.id).value, forType: .string)
                }
                .help("Paste into a Herm composer to preview the text")
                Button("Delete…", icon: .trash, role: .destructive) { deleting = record }
            } label: {
                DockIconButtonLabel(
                    icon: .dotsThree, hasBackground: false, size: DockLayout.iconControlSize,
                    style: DockThemePalette(theme: theme))
            }
            .fixedSize()
            .help("More actions")
            .accessibilityLabel("More actions for \(title)")
        }
        .dockListRow()
        .dockButtonSize(.compact)
    }

    private var textTemplates: [PromptTemplateText] {
        prompts.compactMap { record in
            let text = record.readableText
            guard !text.isEmpty else { return nil }
            return PromptTemplateText(id: record.id, name: record.savedName ?? "Prompt", text: text)
        }
    }

    private func startPlan(decision: Bool) {
        plan = BranchPlan(decision: decision)
        if decision { plan.branches.append(PlanBranch()) }
        plan.expanded = plan.branches.first?.id
        planError = nil
        planning = true
    }

    private func savePlan() {
        guard let text = plan.markdown else { return }
        var record = QuickDraftRecord(destination: QuickDestination(profileID: model.profileScopeID), text: text)
        record.savedName = plan.goal
        store.save(record)
        store.flush()
        if let failure = store.error {
            store.remove(record)
            planError = DockModel.safeUserDiagnostic(failure)
        } else {
            planning = false
        }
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

extension QuickDraftRecord {
    /// The saved text with inline context tokens shown as their titles.
    fileprivate var readableText: String {
        (contexts ?? []).reduce(text) { value, context in
            context.inlineToken.map { value.replacingOccurrences(of: $0, with: "[" + context.title + "]") } ?? value
        }
    }
}

extension PromptRun {
    /// Only adjacent chat turns. Never attribute a notice or a teammate delivery to the preceding prompt.
    static func recorded(_ messages: [ChatMessage]) -> [Self] {
        zip(messages, messages.dropFirst()).reversed().compactMap { input, reply in
            guard input.role == .user, !input.isSteering, input.hasBodyText, !input.isError,
                input.systemEvent == nil, input.kanbanNotice == nil, input.botProfileID == nil,
                reply.role == .hermes, reply.hasBodyText, !reply.isError, reply.systemEvent == nil,
                reply.kanbanNotice == nil, !reply.isBotHandoffReply, reply.botProfileID == nil,
                reply.peerBotReceipt == nil
            else { return nil }
            return Self(
                id: reply.id, model: reply.responseRoute?.displayName ?? reply.modelName ?? "Model not recorded",
                input: input.text, output: reply.text, time: reply.timeLabel)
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
                let text = record.readableText
                ScrollView { Text(verbatim: text).textSelection(.enabled) }.frame(maxHeight: 220)
                Text("Text only. Files and context stay detached.").dockFont(.metadata)
                Button("Insert editable text") {
                    guard owner == model.composerDraftKey,
                        store.savedPrompts(for: model.profileScopeID).contains(record)
                    else { return }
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
