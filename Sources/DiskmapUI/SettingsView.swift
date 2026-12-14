import DiskmapCore
import SwiftUI

public struct DiskmapSettings: View {
    @AppStorage("resultLimit") private var limit = 500
    @AppStorage("hoverDetails") private var hover = true

    public init() {}

    public var body: some View {
        Form {
            Section("Map and search") {
                Toggle("Show details when hovering over the map", isOn: $hover)
                Picker("Maximum search results", selection: $limit) {
                    ForEach([100, 500, 1000], id: \.self) { Text(String($0)).tag($0) }
                }
            }
            Section("Folder permissions") { AccessGuide() }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 440)
    }
}

struct AccessGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start with a folder you can already read. Missing items can make totals look smaller. Full Disk Access is optional and lets Diskmap read private data across your Mac.")
            Text("1. Move Diskmap to Applications. Open System Settings → Privacy & Security.")
            Text("2. Allow only the folders you need if offered. For a wider scan, open Full Disk Access and add or enable Diskmap.")
            Text("3. Quit and reopen Diskmap, then scan again. Return here to remove access when finished.")
            Link("Open Privacy & Security", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
            Link("Apple’s guide to access permissions", destination: URL(string: "https://support.apple.com/en-us/149699")!)
        }.fixedSize(horizontal: false, vertical: true)
    }
}

struct ScanIssues: View {
    let errors: [ScanError]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skipped items (\(errors.count))").font(.title2.bold())
            ForEach(ScanError.byCause(errors), id: \.cause) { group in
                Text("\(group.paths.count) · \(group.cause)").font(.callout)
            }
            List(errors.indices, id: \.self) { i in
                VStack(alignment: .leading) {
                    Text(errors[i].path).textSelection(.enabled)
                    Text(errors[i].cause)
                        .foregroundStyle(.secondary)
                }
            }
            AccessGuide()
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 600, height: 520)
    }
}
