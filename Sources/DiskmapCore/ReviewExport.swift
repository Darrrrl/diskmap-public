import Foundation

public enum ReviewExport {
    public static let byteLimit = 32 * 1024
    /// A folder whose largest child folder holds this share of it is a pass-through and is left out.
    static let passThroughShare = 0.9

    public static func make(_ scan: ScanResult) throws -> Data {
        let volume = try? URL(fileURLWithPath: scan.root.path).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        let shared = AppReview.sharedApplications(for: scan.root)
        return try render(scan, home: Protection.current.home, capacity: volume?.volumeTotalCapacity,
                          available: volume?.volumeAvailableCapacity, now: .now, shared: shared?.root)
    }

    static func render(_ scan: ScanResult, home: String, capacity: Int?, available: Int?, now: Date, shared: Node? = nil) throws -> Data {
        typealias Row = [String: Any]
        func path(_ full: String) -> String {
            if full == home { return "~" }
            if full.hasPrefix(home + "/") { return "~" + full.dropFirst(home.count) }
            return full
        }
        func row(_ node: Node) -> Row {
            ["path": path(node.path), "bytes": node.size]
        }
        // Scan children are already size-sorted. Keep only the largest entries per kind.
        var folders = [Node](), files = [Node]()
        func insert(_ node: Node, into list: inout [Node]) {
            if list.count == 20 && node.size <= list[19].size { return }
            list.insert(node, at: list.firstIndex { $0.size < node.size } ?? list.count)
            if list.count > 20 { list.removeLast() }
        }
        var stack = [scan.root]
        while let parent = stack.popLast() {
            try Task.checkCancellation()
            for node in parent.children where node.size > 0 {
                if node.kind == .directory {
                    let largestChild = node.children.first { $0.kind == .directory }?.size ?? 0
                    if Double(largestChild) < Double(node.size) * passThroughShare { insert(node, into: &folders) }
                    stack.append(node)
                } else if node.kind == .file { insert(node, into: &files) }
            }
        }
        let protection = Protection(home: home)
        let junk = Junk.find(in: scan.root, protection: protection)
        let projects = OldProject.find(in: scan.root, now: now)
        let apps = AppReview.find(in: scan.root, protection: protection, shared: shared)
        try Task.checkCancellation()
        var summary: Row = ["version": 1, "root": path(scan.root.path), "scanBytes": scan.root.size,
                            "fileCount": scan.fileCount, "scanErrors": scan.errors.count,
                            "projectCount": projects.count, "appCount": apps.count]
        summary["volumeBytes"] = capacity
        summary["availableBytes"] = available
        let causes = ScanError.byCause(scan.errors)
        for limit in [20, 10, 5, 2, 1, 0] {
            summary["largestFolders"] = folders.prefix(limit).map(row)
            summary["largestFiles"] = files.prefix(limit).map(row)
            summary["developerFiles"] = junk.map { group -> Row in
                ["category": group.rule.title, "explanation": group.rule.explanation,
                 "bytes": group.size, "count": group.items.count,
                 "examples": group.items.prefix(min(3, limit)).map { row($0.node) }]
            }
            summary["oldProjects"] = projects.prefix(limit).map { project -> Row in
                var entry = row(project.node)
                entry["git"] = project.git.description
                entry["lastModifiedUnix"] = project.node.lastModified
                return entry
            }
            summary["applications"] = apps.prefix(limit).map { app -> Row in
                var entry = row(app.app.node)
                entry["bundleID"] = String(app.bundleID.prefix(255))
                entry["support"] = app.support.prefix(min(6, limit)).map { item -> Row in
                    var file = row(item.node)
                    file["confidence"] = item.match
                    return file
                }
                return entry
            }
            summary["scanErrorCauses"] = causes.map { group -> Row in
                ["cause": group.cause, "count": group.paths.count,
                 "examples": group.paths.prefix(min(3, limit)).map(path)]
            }
            summary["sampleLimit"] = limit
            let data = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys, .withoutEscapingSlashes])
            if data.count <= byteLimit { return data }
        }
        throw CocoaError(.fileWriteOutOfSpace)
    }
}
