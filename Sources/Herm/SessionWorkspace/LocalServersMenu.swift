import SwiftUI

struct LocalServersMenu: View {
    @Environment(\.localPreviewDiscoveryVisible) private var surfaceVisible
    @Environment(\.dockHostVisible) private var hostVisible
    let processIDs: [Int32]
    var active = true
    var focusTerminal: (() -> Void)?
    var openRepository: (() -> Void)?
    var openPreview: ((URL) -> Void)?
    @StateObject private var discovery = LocalPreviewDiscoveryModel()
    @State private var isOpen = false
    private var isActive: Bool { active && surfaceVisible && hostVisible && isOpen }
    private var scope: String { processIDs.map(String.init).joined(separator: ",") + ":\(isActive)" }
    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            LocalPreviewsLabel()
        }
        .buttonStyle(.dockSecondary)
        .help("Open a local development preview")
        .accessibilityLabel("Local previews")
        .dockPopover(isPresented: $isOpen, arrowEdge: .bottom) {
            LocalPreviewsPanel(
                servers: discovery.servers, isRefreshing: discovery.isRefreshing, error: discovery.error,
                refresh: { Task { await discovery.refresh() } },
                focusTerminal: focusTerminal.map { action in
                    {
                        isOpen = false
                        DispatchQueue.main.async { action() }
                    }
                },
                openRepository: openRepository.map { action in
                    {
                        isOpen = false
                        action()
                    }
                },
                open: { server in
                    isOpen = false
                    if let openPreview { openPreview(server.url) } else { InAppBrowser.open(server.url) }
                })
        }
        .task(id: scope) {
            discovery.configure(processIDs: processIDs, active: isActive)
            guard isActive else {
                isOpen = false
                return
            }
            while !Task.isCancelled {
                await discovery.refresh()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .onChange(of: hostVisible) { _, visible in if !visible { isOpen = false } }
        .onChange(of: surfaceVisible) { _, visible in if !visible { isOpen = false } }
        .onDisappear {
            isOpen = false
            discovery.configure(processIDs: processIDs, active: false)
        }
    }
}

struct LocalPreviewsLabel: View {
    var body: some View {
        HStack(spacing: DockSpacing.tight) {
            DockIcon(.globe).dockFont(.body)
            Text("Previews").dockFont(.control)
            DockIcon(.caretDown).dockFont(.compactStatus, weight: .regular)
        }.foregroundStyle(Color.dockPrimaryText)
    }
}

struct LocalPreviewsPanel: View {
    let servers: [LocalPreviewServer]
    let isRefreshing: Bool
    let error: String?
    let refresh: () -> Void
    var focusTerminal: (() -> Void)?
    var openRepository: (() -> Void)?
    let open: (LocalPreviewServer) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DockSpacing.group) {
                Text("Local previews").dockFont(.body, weight: .semibold)
                if error != nil && !servers.isEmpty {
                    Text("Refresh failed").dockStatusPill(tint: .dockWarningFill)
                }
                Spacer(minLength: 0)
                DockIconButton(
                    icon: .arrowsClockwise, label: "Refresh local previews", isBusy: isRefreshing,
                    hasBackground: false, size: 24, action: refresh)
            }
            .dockPadding(.horizontal, DockSpacing.group).dockPadding(.vertical, DockSpacing.control)
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            if servers.isEmpty {
                DockEmptyState(
                    title: error != nil
                        ? "Couldn’t check for previews" : isRefreshing ? "Looking for servers…" : "No servers running",
                    detail: error
                        ?? (isRefreshing
                            ? "Checking ports opened by this session’s terminals."
                            : "Start a development server in a Herm terminal to see it here."),
                    icon: error == nil ? .globe : .warning
                )
                .dockPadding(DockSpacing.group)
                .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(servers) { server in
                            Button {
                                open(server)
                            } label: {
                                HStack(spacing: DockSpacing.group) {
                                    DockIcon(.globe).foregroundStyle(Color.dockSecondaryText)
                                    VStack(alignment: .leading, spacing: DockSpacing.micro) {
                                        Text(server.processName ?? "Process \(server.pid)")
                                            .dockFont(.body, weight: .semibold).lineLimit(1).truncationMode(
                                                .middle)
                                        Text((error == nil ? "Reachable · " : "Stale · ") + server.url.absoluteString)
                                            .dockFont(.machineMetadata)
                                            .foregroundStyle(Color.dockSecondaryText).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    Text(verbatim: ":\(server.port)").monospacedDigit().dockPill()
                                    DockIcon(.arrowUpRight).foregroundStyle(Color.dockSecondaryText)
                                }
                                .dockListRow()
                            }
                            .buttonStyle(.dockHover)
                            .help("Open \(server.url.absoluteString) in the session browser")
                            .accessibilityLabel("Open \(server.processName ?? "process") on port \(server.port)")
                            .disabled(error != nil)
                            HStack {
                                if let focusTerminal {
                                    Button("Terminal", action: focusTerminal).buttonStyle(.dockSecondary)
                                }
                                if let openRepository {
                                    Button("Repository", action: openRepository).buttonStyle(.dockSecondary)
                                }
                                Spacer()
                            }.dockPadding(.horizontal, DockSpacing.group)
                            Divider()
                        }
                    }
                }.frame(height: min(264, CGFloat(servers.count) * 88))
                if let error {
                    Text(error).dockFont(.metadata).foregroundStyle(Color.dockWarning)
                        .dockPadding(.horizontal, DockSpacing.group).dockPadding(.bottom, DockSpacing.control)
                }
            }
            if !servers.isEmpty {
                Text("Listeners from this terminal. Repository opens the bound workspace.")
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    .dockPadding(.horizontal, DockSpacing.group).dockPadding(.vertical, DockSpacing.control)
            }
        }
        .frame(width: 320).foregroundStyle(Color.dockPrimaryText)
        .dockMenuSurface()
    }
}

private struct LocalPreviewDiscoveryVisibleKey: EnvironmentKey {
    static let defaultValue = true
}
extension EnvironmentValues {
    var localPreviewDiscoveryVisible: Bool {
        get { self[LocalPreviewDiscoveryVisibleKey.self] }
        set { self[LocalPreviewDiscoveryVisibleKey.self] = newValue }
    }
}
