import Foundation
import Testing

@testable import Herm

@MainActor
struct CompactionPolicyTests {
    private func trigger(
        _ compression: [String: Any], model: String = "claude-opus-5-6[1m]", provider: String = "anthropic",
        window: Int = 1_000_000
    ) -> Int? {
        HermesCompactionPolicy(config: ["compression": compression])?
            .triggerTokens(model: model, provider: provider, window: window)
    }

    @Test func triggerFollowsHermesSettings() {
        #expect(trigger([:]) == 500_000)
        #expect(trigger(["threshold": 0.75, "threshold_tokens": 200_000]) == 200_000)
        // The longest matching key wins, and a provider-scoped key breaks the tie.
        #expect(trigger(["model_thresholds": ["claude": 0.5, "opus-5-6[1m]": 0.2]]) == 200_000)
        let scoped = ["claude": 0.5, "anthropic:claude": 0.3, "other:claude": 0.1]
        #expect(trigger(["model_thresholds": scoped]) == 300_000)
        // Small windows compact no earlier than 75%, and the 64k floor never fills the window.
        #expect(trigger(["threshold": 0.5], window: 200_000) == 150_000)
        #expect(trigger(["threshold": 0.5], window: 64_000) == 54_400)
    }

    @Test func triggerIsUnknownRatherThanGuessed() {
        #expect(HermesCompactionPolicy(config: nil) == nil)
        #expect(trigger(["enabled": false]) == nil)
        #expect(trigger([:], model: "gpt-5.5", provider: "openai-codex", window: 272_000) == nil)
        let custom = HermesCompactionPolicy(config: ["context": ["engine": "lcm"]])
        #expect(custom?.triggerTokens(model: "m", provider: "p", window: 1_000_000) == nil)
    }

    @Test func unlistedTokensExplainTheGapToTheMeasuredPrompt() {
        let context = ControlCenterModel.parseSessionContext([
            "context_used": 128_000, "context_max": 1_000_000,
            "categories": [["id": "a", "label": "A", "tokens": 90_000], ["id": "b", "label": "B", "tokens": 4_000]],
        ])
        #expect(context.unlistedTokens == 34_000)
        #expect(ControlCenterModel.parseSessionContext(["categories": [["tokens": 5]]]).unlistedTokens == 0)
    }

    @Test func observationsAreBoundedAndOwnedByProfile() {
        let model = DockModel(initialSessionID: "owner")
        for count in 1...30 { model.observeContext("owner", tokens: count, compacted: false) }
        model.observeContext("owner", tokens: 30, compacted: false)
        #expect(model.contextObservations.count == 24)
        #expect(model.contextObservations.first?.tokens == 7)
        model.sessionProfileID = "another"
        model.observeContext("owner", tokens: 50, compacted: false)
        #expect(model.contextObservations.count == 1)
    }

    @Test func compactionIsRecordedOnlyAfterASmallerReading() {
        let model = DockModel(initialSessionID: "owner")
        func status(_ kind: String, _ text: String = "") {
            model.receiveGatewayEvent(
                "status.update", params: ["session_id": "owner", "payload": ["kind": kind, "text": text]])
        }
        model.applyContextUsage(["context_used": 190_000, "context_max": 1_000_000], sessionID: "owner")
        status("compacting", "📦 Pre-API compression: ~224,264 tokens near the context/output limit.")
        status("compacting", "🗜️ Compacting context — summarizing earlier conversation so I can continue...")
        #expect(model.compaction.last?.beforeTokens == 224_264)
        #expect(model.compaction.last?.isManual == false)
        status("compacted")
        #expect(model.compaction.last?.confirmedReduction == nil)
        model.applyContextUsage(["context_used": 108_380, "context_max": 1_000_000], sessionID: "owner")
        #expect(model.compaction.last?.confirmedReduction?.after == 108_380)
    }
}
