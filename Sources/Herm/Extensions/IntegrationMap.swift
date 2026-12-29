import SwiftUI

struct IntegrationMap: View {
    let service: HermesWorkflowRPC
    @Binding var presented: Bool
    @State private var apps: [WorkflowConnector]?
    @State private var groups: [WorkflowToolset]?
    @State private var routines: [IntegrationRoutine]?
    @State private var loading = true
    @State private var revision = 0
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Integration map").fontWeight(.semibold)
                Spacer()
                Button("Refresh") { revision += 1 }.buttonStyle(.dockSecondary).disabled(loading)
                Button("Done") { presented = false }.buttonStyle(.dockSecondary)
            }
            Text("Account apps · Tools and automations: \(service.profileID ?? "Launch profile")")
            Text(
                "Links show declared access, not observed use. Unreported grants and dynamic tool choices aren’t shown."
            )
            .foregroundStyle(Color.dockSecondaryText)
            TextField("Find an app, toolset, skill or workflow", text: $search)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if loading { DockLoadingIndicator("Reading dependencies…") } else { content }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.dockFont(.body).dockPadding(20).frame(width: 640, height: 520)
            .background(Color.dockCanvas)
            .task(id: revision) {
                loading = true
                let jobs = try? await service.routineJobs()
                guard !Task.isCancelled else { return }
                routines = jobs?.map {
                    IntegrationRoutine(
                        id: $0.id, name: $0.name, schedule: $0.schedule, enabled: $0.enabled,
                        toolsets: $0.details.toolsets, skills: $0.details.skills)
                }
                let sets = try? await service.toolsets()
                guard !Task.isCancelled else { return }
                groups = sets
                let connectors = try? await service.connectors()
                guard !Task.isCancelled else { return }
                apps = connectors
                loading = false
            }
    }

    @ViewBuilder private var content: some View {
        Text("Account apps").fontWeight(.semibold)
        if let apps {
            if apps.isEmpty { Text("No apps reported.") }
            ForEach(apps.filter { matches($0.name) }) { app in
                DisclosureGroup(app.name) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let access = app.access {
                            Text(access.summary)
                            Text(
                                access.scopes.isEmpty
                                    ? "No displayable grants reported."
                                    : "Grants: " + access.scopes.joined(separator: ", "))
                            let linked = groups?.filter { !access.tools.isDisjoint(with: $0.tools) } ?? []
                            if linked.isEmpty { Text("No verified tool links. Workflow dependencies unknown.") }
                            ForEach(linked) { group in
                                path(group.id, tools: group.tools.filter(access.tools.contains))
                            }
                        } else {
                            Text("Access unavailable.")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.disclosureGroupStyle(DockDisclosureGroupStyle())
            }
        } else {
            Text("Account connections unavailable.")
        }
        Divider()
        Text("Toolsets and workflows").fontWeight(.semibold)
        if groups == nil { Text("Tool inventory unavailable.") }
        if routines == nil { Text("Workflow inventory unavailable.") }
        let sets = Set((groups ?? []).map(\.id) + (routines ?? []).flatMap(\.toolsets))
        let skills = Set((routines ?? []).flatMap(\.skills))
        if sets.isEmpty && skills.isEmpty { Text("No declared links to show.") }
        ForEach(sets.sorted().filter { matches($0, skill: false) }, id: \.self) { id in
            DisclosureGroup(id) { path(id) }.disclosureGroupStyle(DockDisclosureGroupStyle())
        }
        ForEach(skills.sorted().filter { matches($0, skill: true) }, id: \.self) { id in
            DisclosureGroup("Skill · \(id)") {
                IntegrationPath(
                    title: id, detail: "Referenced by automation", tools: [],
                    routines: routines?.filter { $0.uses(id, skill: true) })
            }.disclosureGroupStyle(DockDisclosureGroupStyle())
        }
    }

    private func matches(_ id: String, skill: Bool? = nil) -> Bool {
        if search.isEmpty || id.localizedCaseInsensitiveContains(search) { return true }
        guard let skill else { return false }
        return routines?.contains { $0.uses(id, skill: skill) && $0.name.localizedCaseInsensitiveContains(search) }
            == true
    }

    private func path(_ id: String, tools: [String]? = nil) -> some View {
        let group = groups?.first { $0.id == id }
        let state = group.map { !$0.enabled ? "Disabled" : ($0.configured ? "Enabled" : "Needs setup") }
        return IntegrationPath(
            title: group?.label ?? id, detail: state ?? "Not listed in tool inventory",
            tools: tools ?? group?.tools ?? [], routines: routines?.filter { $0.uses(id, skill: false) })
    }
}
