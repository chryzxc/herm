import Foundation
import Testing

@testable import Herm

@MainActor
struct SessionRowDetailTests {
    @Test func statusWinsOverPreview() {
        #expect(
            SessionRowDetail.text(title: "Fix tests", preview: "Look at CI", status: .needsApproval, messageCount: 4)
                == "Needs your approval")
    }

    @Test func previewThatRepeatsTitleFallsBackToCount() {
        #expect(
            SessionRowDetail.text(
                title: "Fix the flaky login test", preview: "fix the flaky login test in auth...", status: .none,
                messageCount: 12) == "12 messages")
    }

    @Test func distinctPreviewIsShown() {
        #expect(
            SessionRowDetail.text(
                title: "Login bug", preview: "Why does sign-in fail?", status: .unreadComplete, messageCount: 2)
                == "Why does sign-in fail?")
    }

    @Test func emptySessionHasNoDetail() {
        #expect(SessionRowDetail.text(title: "New chat", preview: nil, status: .none, messageCount: 0) == nil)
        #expect(SessionRowDetail.text(title: "New chat", preview: nil, status: .none, messageCount: 1) == "1 message")
    }
}

@MainActor
struct SessionHoverCardDetailTests {
    @Test func startShowsOnlyWhenItDiffersFromTheLastUpdate() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let later = start.addingTimeInterval(30 * 86_400)
        let both = SessionRowHoverCard.detail(status: .none, startedAt: start, updatedAt: later, messageCount: 3)
        #expect(both?.hasPrefix("Started ") == true)
        #expect(both?.contains(" · Updated ") == true)
        #expect(both?.hasSuffix(" · 3 messages") == true)
        let same = SessionRowHoverCard.detail(status: .none, startedAt: start, updatedAt: start, messageCount: 1)
        #expect(same == "\(SidebarSessionTime.short(start)) · 1 message")
        #expect(SessionRowHoverCard.detail(status: .none, startedAt: nil, updatedAt: nil, messageCount: 0) == nil)
    }
}

struct SessionModelMarkTests {
    @Test func modelNamesMapToTheirProvidersMark() {
        #expect(ProviderMark(modelName: "claude-sonnet-4-5") == .claude)
        #expect(ProviderMark(modelName: "anthropic/claude-opus-4") == .claude)
        #expect(ProviderMark(modelName: "gpt-5.1-codex") == .openAI)
        #expect(ProviderMark(modelName: "o3-mini") == .openAI)
        #expect(ProviderMark(modelName: "gemini-2.5-pro") == .icon("gemini"))
        #expect(ProviderMark(modelName: "deepseek-chat") == .deepSeek)
        #expect(ProviderMark(modelName: "openrouter/auto") == .openRouter)
    }

    @Test func unknownModelsShowNoMark() {
        #expect(ProviderMark(modelName: "") == nil)
        #expect(ProviderMark(modelName: "my-local-finetune") == nil)
    }
}
