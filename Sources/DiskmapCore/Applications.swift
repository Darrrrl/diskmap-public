import Foundation

/// Only associates items present in this scan. Never searches outside the chosen root, except /Applications when the scan includes the home folder.
public struct AppReview: Sendable, Identifiable {
    public let app: JunkItem
    public let bundleID: String
    public let support: [JunkItem]
    public var id: ObjectIdentifier { app.id }

    public static func find(in root: Node, shared: Node? = nil) -> [AppReview] {
        find(in: root, protection: .current, shared: shared)
    }

    /// Scans /Applications separately unless the tree already holds it. Callers keep the result alive while using `.root`.
    public static func sharedApplications(for root: Node) -> ScanResult? {
        sharedApplications(for: root, home: Protection.current.home)
    }

    static func sharedApplications(for root: Node, home: String) -> ScanResult? {
        guard root.path != "/", root.path != "/System/Volumes/Data",
              home == root.path || home.hasPrefix(root.path + "/") else { return nil }
        return try? Scanner.scan(path: "/Applications")
    }

    static func find(in root: Node, protection: Protection, shared: Node? = nil) -> [AppReview] {
        func scanned(_ path: String) -> Node? {
            let base = root.path == "/" ? "/" : root.path + "/"
            if path == root.path { return root }
            guard path.hasPrefix(base) else { return nil }
            return path.dropFirst(base.count).split(separator: "/").reduce(root as Node?) {
                $0?.child(named: String($1))
            }
        }
        let home = protection.home
        let sharedFolder = scanned("/Applications") ?? scanned("/System/Volumes/Data/Applications") ?? shared
        let library = scanned(home + "/Library")
        let locations = ["Application Support", "Caches", "Preferences", "Containers", "Saved Application State", "Logs"]
        func bundles(in folder: Node?) -> [Node] {
            (folder?.children ?? []).filter { $0.kind == .directory && $0.name.lowercased().hasSuffix(".app") }
        }
        let apps = bundles(in: scanned(home + "/Applications")) + bundles(in: sharedFolder).filter {
            !(identifier(of: $0)?.lowercased().hasPrefix("com.apple.") ?? false)
        }
        var identifiers = [ObjectIdentifier: String]()
        var claims = [String: Set<ObjectIdentifier>]()
        for app in apps {
            let name = String(app.name.dropLast(4))
            claims[name.lowercased(), default: []].insert(app.id)
            guard let identifier = identifier(of: app) else { continue }
            identifiers[app.id] = identifier
            claims[identifier.lowercased(), default: []].insert(app.id)
        }
        let entries = locations.flatMap { library?.child(named: $0)?.children ?? [] }
        var matches = [ObjectIdentifier: [JunkItem]]()
        for entry in entries {
            var key = entry.name
            switch entry.parent?.name {
            case "Preferences":
                guard entry.kind == .file, key.hasSuffix(".plist") else { continue }
                key.removeLast(6)
            case "Saved Application State":
                guard entry.kind == .directory, key.hasSuffix(".savedState") else { continue }
                key.removeLast(11)
            default:
                guard entry.kind == .directory else { continue }
            }
            guard let owners = claims[key.lowercased()], owners.count == 1, let owner = owners.first,
                  let identifier = identifiers[owner] else { continue }
            let exact = key == identifier
            guard exact || (entry.parent?.name == "Application Support" && !key.contains(".")) else { continue }
            matches[owner, default: []].append(JunkItem(node: entry, protection: protection,
                match: exact ? "High confidence · exact bundle ID" : "Uncertain · name only"))
        }
        return apps.sorted { $0.size > $1.size }.compactMap { app in
            guard let identifier = identifiers[app.id] else { return nil }
            return AppReview(app: JunkItem(node: app, protection: protection, application: true, match: "Application"),
                             bundleID: identifier, support: (matches[app.id] ?? []).sorted { $0.node.size > $1.node.size })
        }
    }

    private static func identifier(of app: Node) -> String? {
        guard let info = app.child(named: "Contents")?.child(named: "Info.plist"),
              info.kind == .file, info.logicalSize <= 1_048_576,
              info.flags.isDisjoint(with: [.cloudOnly, .unreadable]),
              let data = try? Data(contentsOf: URL(fileURLWithPath: info.path)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = plist["CFBundleIdentifier"] as? String,
              id.contains("."), id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        return id
    }
}
