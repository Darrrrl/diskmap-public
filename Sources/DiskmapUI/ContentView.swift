import DiskmapCore
import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @AppStorage("resultLimit") private var limit = 500
    @State private var model = MapModel()
    @State private var exporting = false
    @State private var cleaning = false
    @State private var choosing = false

    public init() {}

    public var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SearchSidebar()
                .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        } detail: {
            VStack(spacing: 0) {
                if let folder = model.folder {
                    Breadcrumbs(folder: folder)
                    Divider()
                    MapView(folder: folder)
                    Divider()
                    DetailsBar(folder: folder)
                } else if model.progress == nil {
                    ContentUnavailableView {
                        Label("Map a folder", systemImage: "square.grid.3x3.square")
                    } description: {
                        Text("See what fills your Mac. Pick a folder, or a whole disk.")
                    } actions: {
                        Button("Choose Folder…") { choosing = true }
                    }
                } else {
                    Color.clear
                }
            }
            .overlay {
                if let progress = model.progress {
                    ScanningPanel(progress: progress, started: model.scanStarted, path: model.scanPath ?? "")
                }
            }
        }
        .searchable(text: $model.query.text, placement: .sidebar, prompt: "Search names")
        .toolbar {
            ToolbarItemGroup {
                if model.busy {
                    ProgressView().controlSize(.small)
                } else if let last = model.history.last {
                    Button("Undo Trash (\(last.count))", systemImage: "arrow.uturn.backward") {
                        model.undoCleanup()
                    }.disabled(model.progress != nil)
                }
                Button("AI Review…", systemImage: "doc.text.magnifyingglass") { exporting = true }
                    .disabled(model.busy || model.result == nil || model.progress != nil)
                Button("Cleanup…", systemImage: "trash") { cleaning = true }
                    .disabled(model.busy || model.result == nil || model.progress != nil)
                Button("Choose Folder…", systemImage: "folder") { choosing = true }
                    .keyboardShortcut("o").disabled(model.busy)
                Button("Rescan", systemImage: "arrow.clockwise") { model.rescan() }
                    .keyboardShortcut("r")
                    .disabled(model.busy || model.scanPath == nil || model.progress != nil)
            }
        }
        .sheet(isPresented: $exporting) {
            if let result = model.result { ReviewView(result: result) }
        }
        .sheet(isPresented: $cleaning) {
            if let result = model.result { CleanupView(result: result).environment(model) }
        }
        .alert("Cleanup needs attention", isPresented: Binding(get: { model.cleanupError != nil }, set: { if !$0 { model.cleanupError = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.cleanupError ?? "")
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { picked in
            if case .success(let url) = picked { model.scan(url.path) }
        }
        .alert("Scan failed", isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.failure ?? "")
        }
        .task(id: SearchKey(query: model.query, folder: model.folder?.id, limit: limit)) {
            await model.refreshSearch(limit: limit)
        }
        .onAppear {
            // Developer shortcut: `Diskmap <folder>` scans that folder on launch.
            if let path = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) { model.scan(path) }
        }
        .environment(model)
    }
}

private struct SearchKey: Hashable {
    let query: SearchQuery
    let folder: ObjectIdentifier?
    let limit: Int
}

struct MapView: View {
    @AppStorage("hoverDetails") private var hover = true
    @Environment(MapModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let folder: Node

    var body: some View {
        GeometryReader { geometry in
            let layout = model.layout(for: folder, size: geometry.size)
            TreemapCanvas(layout: layout, scheme: scheme)
                .equatable()
                .overlay { Highlights(layout: layout) }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard hover else { return }
                    switch phase {
                    case .active(let point): model.hover(layout.tile(at: point))
                    case .ended: model.hover(nil)
                    }
                }
                .onChange(of: hover) { model.hover(nil) }
                .onTapGesture { point in model.open(layout.tile(at: point)) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Map of \(Format.title(folder)), \(Format.bytes(folder.size))")
    }
}

/// Outlines for the hovered and the selected tile, drawn over the map without redrawing it.
private struct Highlights: View {
    @Environment(MapModel.self) private var model
    let layout: TreemapLayout

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let selection = model.selection, let tile = layout.tiles.first(where: { $0.node === selection }) {
                outline(tile.rect, color: .accentColor, width: 2.5)
            }
            if let hovered = model.hovered {
                outline(hovered.rect, color: .primary.opacity(0.7), width: 1.5)
            }
        }
        .allowsHitTesting(false)
    }

    private func outline(_ rect: CGRect, color: Color, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .strokeBorder(color, lineWidth: width)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }
}

struct Breadcrumbs: View {
    @Environment(MapModel.self) private var model
    let folder: Node

    var body: some View {
        let chain = folder.ancestors + [folder]
        HStack(spacing: 4) {
            ForEach(Array(chain.enumerated()), id: \.offset) { index, node in
                if index > 0 {
                    Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                }
                if node === folder {
                    Text(Format.title(node)).fontWeight(.semibold)
                } else {
                    Button(Format.title(node)) { model.show(folder: node) }
                        .buttonStyle(.borderless)
                        .help(node.path)
                }
            }
            Spacer()
            Text(Format.bytes(folder.size)).foregroundStyle(.secondary).monospacedDigit()
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 32)
    }
}

/// Details of the hovered tile, else the selection, else the folder.
struct DetailsBar: View {
    @State private var issues = false
    @Environment(MapModel.self) private var model
    let folder: Node

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                if let hovered = model.hovered, case .rest(let count, let size) = hovered.content {
                    Text("\(Text("\(count) smaller items").fontWeight(.semibold))  \(Text(Format.bytes(size)).foregroundStyle(.secondary))")
                    Text("Too small to draw one by one. Open the folder or use search to list them.").foregroundStyle(.secondary)
                } else {
                    let node = model.hovered?.node ?? model.selection ?? folder
                    Text("\(Text(node === folder ? Format.title(node) : node.name).fontWeight(.semibold))  \(Text(Format.bytes(node.size)).foregroundStyle(.secondary))")
                    Text(([node.path, Format.changed(node.lastModified)] + Format.notes(node)).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                }
            }
            .lineLimit(1)
            Spacer()
            if let errors = model.result?.errors, !errors.isEmpty {
                Button { issues = true } label: {
                    Label("\(errors.count) \(errors.count == 1 ? "item" : "items") couldn't be read", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                }
                .sheet(isPresented: $issues) { ScanIssues(errors: errors) }
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .frame(height: 44)
    }
}

struct SearchSidebar: View {
    @Environment(MapModel.self) private var model

    private static let sizes: [(String, Int64)] = [("Any size", 0), ("Over 10 MB", 10_000_000), ("Over 100 MB", 100_000_000), ("Over 1 GB", 1_000_000_000)]
    private static let ages: [(String, TimeInterval?)] = [("Any time", nil), ("6 months", 182 * 86_400), ("1 year", 365 * 86_400), ("2 years", 730 * 86_400)]

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Show", selection: $model.query.show) {
                Text("Files").tag(SearchQuery.Show.files)
                Text("Folders").tag(SearchQuery.Show.folders)
                Text("Both").tag(SearchQuery.Show.both)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Picker("Size", selection: $model.query.minimumSize) {
                ForEach(Self.sizes, id: \.1) { Text($0.0).tag($0.1) }
            }
            Picker("Unchanged for", selection: $model.query.unchangedFor) {
                ForEach(Self.ages, id: \.1) { Text($0.0).tag($0.1) }
            }
            if model.folder != nil {
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)

        List(selection: Binding(
            get: { model.selection?.id },
            set: { id in if let node = model.found.nodes.first(where: { $0.id == id }) { model.reveal(node) } }
        )) {
            ForEach(model.found.nodes) { node in
                ResultRow(node: node, base: model.folder)
                    .tag(node.id)
            }
        }
        }
    }

    private var summary: String {
        let total = model.found.total, shown = model.found.nodes.count
        if total == 0 { return "Nothing matches in \(model.folder.map(Format.title) ?? "this folder")." }
        return shown < total ? "Largest \(shown) of \(total.formatted()) matches" : "\(total.formatted()) \(total == 1 ? "match" : "matches"), largest first"
    }
}

private struct ResultRow: View {
    let node: Node
    let base: Node?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Label(node.name, systemImage: node.kind == .directory ? "folder" : "doc")
                    .lineLimit(1)
                Text(where_).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(Format.bytes(node.size)).monospacedDigit().foregroundStyle(.secondary)
        }
        .help(node.path)
    }

    /// The containing folder, relative to the folder being shown.
    private var where_: String {
        guard let parent = node.parent else { return "" }
        let full = parent.path, prefix = base?.path ?? ""
        return full == prefix ? "in this folder" : full.hasPrefix(prefix + "/") ? String(full.dropFirst(prefix.count + 1)) : full
    }
}

struct ScanningPanel: View {
    @Environment(MapModel.self) private var model
    let progress: ScanProgress
    let started: Date
    let path: String

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            VStack(spacing: 10) {
                ProgressView().controlSize(.large)
                Text("Scanning \((path as NSString).lastPathComponent)…").font(.title3)
                Text("\(progress.fileCount.formatted()) files · \(Format.bytes(progress.bytesFound)) · \(Int(context.date.timeIntervalSince(started))) s")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Cancel") { model.cancelScan() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
