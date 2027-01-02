import SwiftUI

struct KanbanTenantPill: View {
    let tenant: String?

    var body: some View {
        if let tenant, !tenant.isEmpty {
            Text(verbatim: tenant)
                .lineLimit(1)
                .dockPill()
                .help("Tenant: \(tenant)")
                .accessibilityLabel("Tenant: \(tenant)")
        }
    }
}
