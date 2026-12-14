import SwiftUI

struct GatewayResourcePreview: View {
    let readings: [GatewayResourceMonitor.Reading]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Color.dockBorder.frame(height: DockLayout.hairline)
            ViewThatFits(in: .vertical) {
                gateways.fixedSize(horizontal: false, vertical: true)
                ScrollView { gateways }
            }
            .frame(maxHeight: 360)
        }
        .frame(width: 344)
        .foregroundStyle(Color.dockPrimaryText)
    }

    private var header: some View {
        HStack(spacing: DockSpacing.control) {
            DockIcon(.gauge, size: 14, color: .dockSecondaryText).accessibilityHidden(true)
            Text("Gateway resources").dockFont(.rowTitle, weight: .regular).accessibilityAddTraits(.isHeader)
            Spacer(minLength: DockSpacing.control)
            if let peak = GatewayResourceMonitor.Reading.peak(in: readings) {
                Text("Peak \(peak.percentLabel)")
                    .monospacedDigit()
                    .foregroundStyle(peak.level.tint)
                    .dockPill(tint: peak.level == .normal ? nil : peak.level.tint)
            }
        }
        .dockPadding(.horizontal, DockSpacing.section)
        .dockPadding(.vertical, DockSpacing.group)
    }

    private var gateways: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            ForEach(readings) { gateway($0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockPadding(.horizontal, DockSpacing.section)
        .dockPadding(.vertical, DockSpacing.group)
    }

    private func gateway(_ reading: GatewayResourceMonitor.Reading) -> some View {
        VStack(alignment: .leading, spacing: DockSpacing.tight) {
            HStack(spacing: DockSpacing.tight) {
                DockIcon(.hardDrives, size: 12, color: .dockPrimaryText).accessibilityHidden(true)
                Text(reading.name)
                    .dockFont(.metadata, weight: .regular)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .help(reading.name)
                Spacer(minLength: DockSpacing.control)
                if !reading.isConnected {
                    connectionStatus("Disconnected", tint: .dockDestructive)
                } else if reading.isStale {
                    connectionStatus("Not current", tint: .dockWarning)
                } else if reading.resources == nil {
                    connectionStatus("Stats unavailable", tint: .dockWarning)
                } else {
                    connectionStatus("Connected", tint: .dockSuccess)
                }
            }
            .dockPadding(.horizontal, DockSpacing.control)
            .dockPadding(.vertical, DockSpacing.micro)
            .dockWell(.sunken, stroke: Color.dockSecondaryText.opacity(0.42))
            if let resources = reading.resources {
                metric("RAM", resources.memory, stale: reading.isStale)
                metric("Storage", resources.storage, stale: reading.isStale)
                metric("CPU", resources.cpu, stale: reading.isStale)
            }
        }
    }

    private func connectionStatus(_ title: String, tint: Color) -> some View {
        Text(title)
            .foregroundStyle(tint)
            .dockPill(tint: tint, compact: true)
            .fixedSize()
    }

    private func status(_ title: String) -> some View {
        Text(title).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
    }

    private func metric(_ title: String, _ metric: HermesGatewayResources.Metric?, stale: Bool) -> some View {
        HStack(spacing: DockSpacing.group) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DockSpacing.tight) {
                    Text(title).dockFont(.metadata, weight: .regular)
                    if let metric, !stale, metric.level != .normal {
                        Text(metric.level.title)
                            .foregroundStyle(metric.level.tint)
                            .dockPill(tint: metric.level.tint, compact: true)
                    }
                }
                if let metric, let used = metric.usedBytes, let total = metric.totalBytes {
                    let amount = ByteCountFormatter.string(fromByteCount: used, countStyle: .file)
                    let capacity = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                    status("\(amount) of \(capacity)")
                }
            }
            Spacer(minLength: 0)
            if let metric {
                let tint = stale ? Color.dockMetadataText : metric.level.tint
                DockProgressBar(
                    fraction: metric.fraction, tint: tint,
                    track: .dockBorderLight
                )
                .frame(width: 72)
                Text(metric.percentLabel).dockFont(.metadata, weight: .regular)
                    .foregroundStyle(stale ? Color.dockSecondaryText : metric.level.tint)
                    .frame(minWidth: 36, alignment: .trailing)
                    .fixedSize()
            } else {
                status("Unavailable")
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

extension HermesGatewayResources.Metric {
    var percentLabel: String {
        min(level == .full ? 100 : 99, Int((fraction * 100).nextUp)).formatted(.percent.scale(1))
    }
}

extension HermesGatewayResources.Metric.Level {
    var tint: Color {
        switch self {
        case .normal: .dockSecondaryText
        case .high: .dockWarning
        case .critical, .full: .dockDestructive
        }
    }

    var title: String {
        switch self {
        case .normal: "Normal"
        case .high: "High"
        case .critical: "Near limit"
        case .full: "At limit"
        }
    }
}
