import DiskmapCore
import SwiftUI

private enum SectionChoice: String, CaseIterable {
    case developer = "Developer Files"
    case projects = "Old Projects"
    case apps = "Apps & Support"
}

private struct ReviewGroup: Identifiable, Sendable {
    let id: String
    let title: String
    let explanation: String
    let bulk: Bool
    let items: [JunkItem]
}

struct CleanupView: View {
    let result: ScanResult
    @Environment(MapModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var section = SectionChoice.developer
    @State private var groups: [ReviewGroup]?
    @State private var projects: [OldProject]?
    @State private var selected = Set<ObjectIdentifier>()
    @State private var reviewing = false

    var body: some View {
        let items = (groups ?? []).flatMap(\.items).filter { selected.contains($0.id) }
        let total = Format.bytes(items.reduce(0) { $0 + $1.node.size })
        VStack(alignment: .leading, spacing: 12) {
            Text(reviewing ? "Review before moving to Trash" : "Cleanup")
                .font(.title2.bold())
            Text(result.root.path).foregroundStyle(.secondary).textSelection(.enabled)
            if !reviewing {
                Picker("Category", selection: $section) {
                    ForEach(SectionChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented)
                .onChange(of: section) {
                    selected.removeAll()
                    groups = nil
                    projects = nil
                }
            }
            if section == .projects, let projects {
                projectList(projects)
            } else if let groups {
                if groups.isEmpty {
                    ContentUnavailableView(section == .apps ? "No eligible apps" : "No developer files found",
                                           systemImage: "checkmark.circle",
                                           description: Text(section == .apps
                                               ? "Scan your home folder to match apps in ~/Applications and /Applications with support files in ~/Library."
                                               : "No cleanup rules matched this scan."))
                } else {
                    List {
                        ForEach(groups) { group in
                            let visible = reviewing ? group.items.filter { selected.contains($0.id) } : group.items
                            if !visible.isEmpty {
                                Section {
                                    Text(group.explanation).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    ForEach(visible) { item in
                                        row(item)
                                    }
                                } header: {
                                    HStack {
                                        Text(group.title)
                                        Spacer()
                                        Text(Format.bytes(visible.reduce(0) { $0 + $1.node.size }))
                                        if !reviewing && group.bulk {
                                            let ids = Set(visible.filter { $0.protectedReason == nil }.map(\.id))
                                            let all = ids.isSubset(of: selected)
                                            Button(all ? "Clear" : "Select All") {
                                                if all { selected.subtract(ids) } else { selected.formUnion(ids) }
                                            }.disabled(ids.isEmpty)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                    Text("Folders move with all their contents. Space is reclaimed only after you empty Trash.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Checking scan…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if section == .projects {
                    Text("Inactive for at least 90 days").foregroundStyle(.secondary)
                } else {
                    Text("\(items.count) selected · \(total)").monospacedDigit()
                }
                Spacer()
                Button(reviewing ? "Back" : "Cancel") {
                    if reviewing { reviewing = false } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                if reviewing {
                    Button("Move to Trash", role: .destructive) {
                        model.move(items, in: result)
                        dismiss()
                    }
                } else if section != .projects {
                    Button("Review Selection…") { reviewing = true }.disabled(items.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 720, height: 520)
        .task(id: section) {
            let category = section
            let loaded = await Self.load(category, result.root)
            guard !Task.isCancelled, category == section else { return }
            groups = loaded.0
            projects = loaded.1
        }
    }

    @concurrent nonisolated private static func load(_ section: SectionChoice, _ root: Node) async -> ([ReviewGroup]?, [OldProject]?) {
        switch section {
        case .developer:
            return (Junk.find(in: root).map {
                ReviewGroup(id: $0.id, title: $0.rule.title, explanation: $0.rule.explanation,
                            bulk: $0.rule.allowsBulkSelection, items: $0.items)
            }, nil)
        case .projects:
            return (nil, OldProject.find(in: root))
        case .apps:
            let shared = AppReview.sharedApplications(for: root)
            return (AppReview.find(in: root, shared: shared?.root).map {
                ReviewGroup(id: $0.app.path, title: $0.app.node.name,
                            explanation: $0.bundleID + " · Quit the app first. Support files can contain documents and settings.",
                            bulk: false, items: [$0.app] + $0.support)
            }, nil)
        }
    }

    @ViewBuilder private func projectList(_ projects: [OldProject]) -> some View {
        if projects.isEmpty {
            ContentUnavailableView("No inactive projects", systemImage: "folder",
                                   description: Text("No recognized project has been inactive for 90 days."))
        } else {
            List(projects) { project in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Format.title(project.node)).fontWeight(.medium)
                        Text(project.node.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        switch project.git {
                        case .checked(false, false), .absent:
                            Text(project.git.description).foregroundStyle(.secondary)
                        default:
                            Label(project.git.description, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text(Format.bytes(project.node.size)).monospacedDigit()
                        Text(Format.changed(project.node.lastModified)).font(.caption)
                        Button("Show in Map") {
                            model.show(folder: project.node)
                            dismiss()
                        }
                    }
                }.padding(.vertical, 4)
            }.listStyle(.inset)
            Text("Git checks use local remote-tracking data, which may be outdated. Check nested repositories separately.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func row(_ item: JunkItem) -> some View {
        HStack(alignment: .top) {
            if !reviewing {
                Toggle("Select " + item.node.name, isOn: Binding(
                    get: { selected.contains(item.id) },
                    set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }
                )).labelsHidden().disabled(item.protectedReason != nil)
            }
            VStack(alignment: .leading) {
                Text(item.node.name).fontWeight(.medium)
                if let match = item.match {
                    Text(match).font(.caption.bold())
                        .foregroundStyle(match.hasPrefix("Uncertain") ? Color.orange : Color.secondary)
                }
                Text(item.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let reason = item.protectedReason {
                    Label(reason, systemImage: "lock").font(.caption)
                }
            }
            Spacer()
            Text(Format.bytes(item.node.size)).monospacedDigit()
        }.padding(.vertical, 3)
    }
}
