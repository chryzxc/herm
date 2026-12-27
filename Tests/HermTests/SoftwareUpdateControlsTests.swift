import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct SoftwareUpdateControlsTests {
    @Test(
        arguments: [true, false],
        [
            HermBuildInfo(channel: "dev", commit: nil, isDebug: true),
            HermBuildInfo(channel: "dev", commit: "aaaaaaaa", isDebug: true),
            HermBuildInfo(channel: "dev", commit: "bbbbbbbb", isDebug: true),
            HermBuildInfo(channel: "stable", commit: nil, isDebug: false),
            HermBuildInfo(channel: "nightly", commit: "aaaaaaaa", isDebug: false),
        ])
    func bothSurfacesShowTheBuildChoiceAndAgentVersions(compact: Bool, build: HermBuildInfo) async throws {
        let application = NSApplication.shared
        let accessibility = application.value(forKey: "accessibilityEnhancedUserInterface")
        application.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { application.setValue(accessibility, forKey: "accessibilityEnhancedUserInterface") }

        let agent = HermesUpdateService(
            readVersion: { (true, "Hermes Agent v0.20.0 (2026.11.22)") },
            readRelease: {
                .success(
                    HermesLatestRelease(
                        tag: "v0.21.0", marketing: "0.21.0", name: nil, publishedAt: nil,
                        pageURL: "https://github.com/NousResearch/hermes-agent/releases/tag/v0.21.0"))
            },
            launchUpdate: { _ in Issue.record("Showing the controls must not launch an update.") }
        )
        let offersNightly = build.channel != .nightly
        let latest = HermRelease(
            version: offersNightly ? "nightly bbbbbbbb" : "1.1.0", pageURL: nil,
            assetURL: URL(string: "https://api.github.com/repos/chryzxc/herm/releases/assets/1")!, digest: nil,
            commit: offersNightly ? String(repeating: "b", count: 40) : nil,
            updatedAt: ISO8601Parsing.date("2026-11-22T03:00:00Z"), nightlyVersion: offersNightly ? "1.1.0-dev" : nil)
        let app = HermAppUpdater(
            build: build, currentVersion: build.channel == .dev ? nil : "1.0.0",
            fetchAlternate: { _ in latest },
            saveAlternate: { _, _ in
                Issue.record("Showing the controls must not download a disk image.")
                throw CocoaError(.userCancelled)
            })
        let host = NSHostingView(
            rootView: VStack {
                SoftwareUpdateControls(appUpdater: app, agentUpdateService: agent, compact: compact)
            }
            .environment(\.dockIsPopover, compact)
            .dockPresentationSurface())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: compact ? 360 : 640, height: 480),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        let otherTitle = offersNightly ? "Nightly from main" : "Stable release"
        let summary = offersNightly ? "Nightly from main · 1.1.0-dev · bbbbbbbb" : "Stable release · Version 1.1.0"
        var labels: [String] = []
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            labels = accessibilityText(in: host)
            if labels.contains("v0.21.0") && labels.contains("Download \(otherTitle)") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(agent.phase == .updateAvailable)
        let appTitle = try #require(labels.firstIndex(of: "Herm"))
        let current = try #require(labels.firstIndex(of: "Current build"))
        let other = try #require(labels.firstIndex { $0.hasPrefix(summary) })
        let agentTitle = try #require(labels.firstIndex(of: "Hermes Agent"))
        try #require(appTitle < current && current < other && other < agentTitle)
        let running = labels[current..<other]
        if let badge = build.badge(includesCommit: true) {
            #expect(running.contains("Herm \(badge) build") || running.contains(badge))
        }
        if let version = app.currentVersion { #expect(running.contains(version)) }
        let alternate = labels[other..<agentTitle]
        #expect(alternate.contains { $0.hasPrefix(summary) && $0.contains(latest.alternateLabel(for: build)) })
        #expect(alternate.contains { $0.hasPrefix(summary) && $0.contains("Updated ") })
        #expect(alternate.contains("Download \(otherTitle)"))
        if compact {
            let notes = try #require(labels.firstIndex(of: "Hermes Agent release notes"))
            let installed = try #require(labels.firstIndex(of: "Installed"))
            #expect(notes < installed)
            #expect(labels.contains("v0.20.0"))
            #expect(labels.contains("Build 2026.11.22"))
        } else {
            #expect(labels.contains("v0.20.0 (2026.11.22)"))
        }
        #expect(labels.contains("v0.21.0"))
        #expect(labels.contains("Update Hermes Agent"))
    }

    private func accessibilityText(in element: AnyObject) -> [String] {
        let value: String? =
            if element.accessibilityRole?() == .staticText, let object = element as? NSObject {
                object.perform(NSSelectorFromString("accessibilityValue"))?.takeUnretainedValue() as? String
            } else {
                nil
            }
        let labels = [element.accessibilityLabel?(), element.accessibilityTitle?(), value].compactMap { $0 }
        return labels + (element.accessibilityChildren?() ?? []).flatMap { accessibilityText(in: $0 as AnyObject) }
    }
}
