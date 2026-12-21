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
        .frame(width: 376)
        .foregroundStyle(Color.dockPrimaryText)
    }

    private var header: some View {
        HStack(spacing: DockSpacing.control) {
            DockIcon(.gauge, size: 14, color: .dockSecondaryText).accessibilityHidden(true)
            Text("Gateway resources").dockFont(.rowTitle, weight: .semibold).accessibilityAddTraits(.isHeader)
            Spacer(minLength: DockSpacing.control)
            if let peak = Self.peakSummary(in: readings) {
                Text(peak.title)
                    .monospacedDigit()
                    .dockStatusPill(tint: peak.metric.level.pillTint)
            }
        }
        .dockPadding(.horizontal, DockSpacing.section)
        .dockPadding(.vertical, DockSpacing.group)
    }

    static func peakSummary(in readings: [GatewayResourceMonitor.Reading])
        -> (title: String, metric: HermesGatewayResources.Metric)?
    {
        guard let peak = GatewayResourceMonitor.Reading.peak(in: readings),
            let resources = readings.first(where: { !$0.isStale && $0.resources?.peak == peak })?.resources
        else { return nil }
        let name = resources.memory == peak ? "RAM" : resources.storage == peak ? "storage" : "CPU"
        return ("Peak \(name) \(peak.percentLabel)", peak)
    }

    private var gateways: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(readings) { reading in
                if reading.id != readings.first?.id {
                    Color.dockBorder.frame(height: DockLayout.hairline)
                }
                gateway(reading)
                    .dockPadding(.vertical, DockSpacing.group)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockPadding(.horizontal, DockSpacing.section)
    }

    private func gateway(_ reading: GatewayResourceMonitor.Reading) -> some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            HStack(spacing: DockSpacing.tight) {
                DockIcon(.hardDrives, size: 16, color: .dockPrimaryText).accessibilityHidden(true)
                Text(reading.name)
                    .dockFont(.navigation, weight: .semibold)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .help(reading.name)
                Spacer(minLength: DockSpacing.control)
                if !reading.isConnected {
                    connectionStatus("Disconnected", tint: .dockDestructiveFill)
                } else if reading.isStale {
                    connectionStatus("Not current", tint: .dockWarningFill)
                } else if reading.resources == nil {
                    connectionStatus("Stats unavailable", tint: .dockWarningFill)
                } else {
                    connectionStatus("Connected", tint: .dockSuccessFill)
                }
            }
            if let resources = reading.resources {
                metric("CPU", .cpu, resources.cpu, stale: reading.isStale)
                metric("RAM", .memory, resources.memory, stale: reading.isStale)
                metric("Storage", .hardDrive, resources.storage, stale: reading.isStale)
            }
        }
    }

    private func connectionStatus(_ title: String, tint: Color) -> some View {
        Text(title)
            .dockStatusPill(tint: tint, compact: true)
            .fixedSize()
    }

    private func metric(
        _ title: String, _ icon: Ph, _ metric: HermesGatewayResources.Metric?, stale: Bool
    ) -> some View {
        VStack(spacing: DockSpacing.micro) {
            HStack(spacing: DockSpacing.tight) {
                DockIcon(icon, size: 14, color: .dockSecondaryText).accessibilityHidden(true)
                Text(title).dockFont(.rowTitle).fixedSize()
                if let metric {
                    if let used = metric.usedBytes, let total = metric.totalBytes {
                        let amount = ByteCountFormatter.string(fromByteCount: used, countStyle: .file)
                        let capacity = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                        Text("\(amount) / \(capacity)")
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockSecondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if !stale, metric.level != .normal {
                        Text(metric.level.title)
                            .dockStatusPill(tint: metric.level.pillTint, compact: true)
                            .fixedSize()
                    }
                    Text(metric.percentLabel)
                        .dockFont(.rowTitle, weight: .semibold)
                        .foregroundStyle(stale ? Color.dockSecondaryText : metric.level.tint)
                        .fixedSize()
                } else {
                    Spacer()
                    Text("Unavailable").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                }
            }
            if let metric {
                DockProgressBar(
                    fraction: metric.fraction, tint: stale ? .dockMetadataText : metric.level.tint,
                    height: 5, track: .dockBorderLight
                )
                .accessibilityHidden(true)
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
    var pillTint: Color? {
        switch self {
        case .normal: nil
        case .high: .dockWarningFill
        case .critical, .full: .dockDestructiveFill
        }
    }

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
