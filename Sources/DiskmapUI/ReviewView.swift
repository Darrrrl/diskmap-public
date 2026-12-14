import DiskmapCore
import SwiftUI
import UniformTypeIdentifiers

struct ReviewView: View {
    let result: ScanResult
    @Environment(\.dismiss) private var dismiss
    @State private var summary: Data?
    @State private var preview = ""
    @State private var failure: String?
    @State private var share: ReviewShare?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AI storage review").font(.title2.bold())
            Text("Check the names and paths below before sharing. The summary contains metadata, including Git status and app identifiers. No file contents are included.")
            if let summary {
                Text("JSON preview · " + Format.bytes(Int64(summary.count))).font(.headline)
                ScrollView {
                    Text(preview).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                if let share {
                    Label("MCP sharing is active until you close this window or stop sharing.", systemImage: "link")
                    Text("Use this local stdio server configuration. Anyone with this token on your Mac can read this snapshot. Clients may retain a copy.")
                        .font(.callout)
                    Text(configuration(share)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
                HStack {
                    Button("Save JSON…") { save(summary) }
                    if let share {
                        Button("Stop Sharing") { share.revoke(); self.share = nil }
                    } else {
                        Button("Share via MCP") {
                            do { share = try ReviewShare(summary) }
                            catch { failure = error.localizedDescription }
                        }
                    }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            } else {
                ProgressView("Preparing summary…").frame(maxWidth: .infinity, maxHeight: .infinity)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 720, height: 560)
        .onDisappear { share?.revoke() }
        .alert("Review unavailable", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { if summary == nil { dismiss() } }
        } message: { Text(failure ?? "") }
        .task {
            do {
                let (data, pretty) = try await Self.prepare(result)
                preview = pretty
                summary = data
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
    }

    @concurrent nonisolated private static func prepare(_ scan: ScanResult) async throws -> (Data, String) {
        let data = try ReviewExport.make(scan)
        let json = try JSONSerialization.jsonObject(with: data)
        let pretty = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return (data, String(decoding: pretty, as: UTF8.self))
    }

    private func configuration(_ share: ReviewShare) -> String {
        let bundle = Bundle.main
        let helper = bundle.bundleURL.pathExtension == "app"
            ? bundle.bundleURL.appending(path: "Contents/Helpers/diskmap-mcp")
            : bundle.bundleURL.appending(path: "diskmap-mcp")
        let config: [String: Any] = ["command": helper.path, "args": [share.token.uuidString]]
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private func save(_ data: Data) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "diskmap-review.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) }
        catch { failure = error.localizedDescription }
    }
}
