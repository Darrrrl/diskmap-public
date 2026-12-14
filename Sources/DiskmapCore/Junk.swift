import Foundation

/// A kind of developer junk: what it is, why it is safe to remove, and how to recognise it.
public struct JunkRule: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let explanation: String
    /// Sensitive items require individual selection.
    public let allowsBulkSelection: Bool
    let matches: @Sendable (Node) -> Bool
}

public struct JunkItem: Sendable, Identifiable {
    public let node: Node
    public let path: String

    let application: Bool
    public let match: String?

    init(node: Node, protection: Protection, application: Bool = false, match: String? = nil) {
        self.application = application
        self.match = match
        self.node = node
        path = node.path
        if let reason = protection.reason(for: path, application: application) {
            protectedReason = reason
        } else if node.kind != .file && node.kind != .directory {
            protectedReason = "Links and special files cannot be moved"
        } else {
            protectedReason = Self.incomplete(node) ? "Contains items that could not be scanned locally" : nil
        }
    }

    static func incomplete(_ node: Node) -> Bool {
        !node.flags.isDisjoint(with: [.otherVolume, .unreadable, .cloudOnly])
            || node.children.contains(where: incomplete)
    }
    /// Set when the item sits somewhere diskmap never trashes; such items cannot be selected.
    public let protectedReason: String?
    public var id: ObjectIdentifier { node.id }
}

public struct JunkGroup: Sendable, Identifiable {
    public let rule: JunkRule
    /// Largest first.
    public let items: [JunkItem]
    public var size: Int64 { items.reduce(0) { $0 + $1.node.size } }
    public var id: String { rule.id }
}

public enum Junk {
    public static let rules: [JunkRule] = [
        JunkRule(id: "derived-data", title: "Xcode DerivedData",
                 explanation: "Xcode build files and indexes. Xcode makes them again the next time you build; that first build is slower.",
                 allowsBulkSelection: true) { node in
            node.kind == .directory && node.parentName == "DerivedData" && node.isUnder(["Library", "Developer", "Xcode", "DerivedData"])
        },
        JunkRule(id: "node-modules", title: "node_modules",
                 explanation: "Installed JavaScript packages. Run npm install (or yarn, pnpm) to get them back when you work on the project again.",
                 allowsBulkSelection: true) { node in
            node.kind == .directory && node.name == "node_modules" && node.hasSibling("package.json")
        },
        JunkRule(id: "rust-target", title: "Rust build folders",
                 explanation: "Build output of Rust projects. cargo build makes it again.",
                 allowsBulkSelection: true) { node in
            node.kind == .directory && node.name == "target" && node.hasSibling("Cargo.toml")
                && ["CACHEDIR.TAG", "debug", "release"].contains { node.child(named: $0) != nil }
        },
        JunkRule(id: "device-support", title: "Xcode device support",
                 explanation: "Debug symbols Xcode copied from an iPhone, Watch or other device. Xcode copies them again when you connect that device.",
                 allowsBulkSelection: true) { node in
            node.kind == .directory && node.parentName?.hasSuffix(" DeviceSupport") == true && node.isUnder(["Library", "Developer", "Xcode", nil])
        },
        JunkRule(id: "simulators", title: "Simulator devices",
                 explanation: "Simulator devices with the apps and data inside them. Quit Simulator first. Not selected for you, because you may still use some.",
                 allowsBulkSelection: false) { node in
            node.kind == .directory && node.parentName == "Devices" && UUID(uuidString: node.name) != nil
                && node.isUnder(["Library", "Developer", "CoreSimulator", "Devices"])
        },
        JunkRule(id: "caches", title: "Caches",
                 explanation: "Files apps and package managers keep to work faster. They make them again when needed; the next launch or install may be slower.",
                 allowsBulkSelection: true) { node in
            (node.parentName == "Caches" && node.isUnder(["Users", nil, "Library", "Caches"]))
                || (node.kind == .directory && node.name == "_cacache" && node.isUnder(["Users", nil, ".npm"]))
        },
        JunkRule(id: "docker", title: "Docker disk",
                 explanation: "Docker's disk with all images, containers and volumes. Trashing it resets Docker; quit Docker first. Not selected for you: docker system prune frees space more gently.",
                 allowsBulkSelection: false) { node in
            node.kind == .file && node.name == "Docker.raw"
                && node.isUnder(["Library", "Containers", "com.docker.docker", "Data", "vms", nil, "data"])
        },
        JunkRule(id: "ai-models", title: "AI models",
                 explanation: "Downloaded AI model files. Public models can be downloaded again, but they are large, and models you trained or converted yourself may exist only here. Remove models you no longer use in the app that downloaded them (ollama rm, LM Studio) when you can. Not selected for you.",
                 allowsBulkSelection: false) { node in
            if node.kind == .file {
                return node.size >= 104_857_600 && [".gguf", ".safetensors", ".ckpt"].contains { node.name.lowercased().hasSuffix($0) }
            }
            return node.kind == .directory && (
                (node.name.hasPrefix("models--") && node.isUnder([".cache", "huggingface", "hub"]))
                || node.isUnder([".lmstudio", "models", nil]) || node.isUnder([".cache", "lm-studio", "models", nil])
                || (node.name == "models" && node.isUnder([".ollama"])))
        },
    ]

    /// Junk anywhere inside `root`, grouped by rule, biggest group first. Nothing inside a match is looked at again.
    public static func find(in root: Node) -> [JunkGroup] {
        find(in: root, protection: .current)
    }

    static func find(in root: Node, protection: Protection) -> [JunkGroup] {
        var found: [String: [Node]] = [:]
        var stack = root.children
        while let node = stack.popLast() {
            if node.kind == .directory && node.name.lowercased().hasSuffix(".app") { continue }
            if let rule = rules.first(where: { $0.matches(node) }) {
                if node.size > 0 { found[rule.id, default: []].append(node) }
                continue
            }
            if node.kind == .directory { stack += node.children }
        }
        return rules.compactMap { rule -> JunkGroup? in
            guard let nodes = found[rule.id] else { return nil }
            let items = nodes.sorted { $0.size > $1.size }.map { JunkItem(node: $0, protection: protection) }
            return JunkGroup(rule: rule, items: items)
        }
        .sorted { $0.size > $1.size }
    }
}

extension Node {
    /// The folder directly above, by name; works for the scan root too, whose name is a full path.
    var parentName: String? {
        guard let parent else { return nil }
        return parent.parent == nil ? (parent.name as NSString).lastPathComponent : parent.name
    }

    /// True when the folders directly above match `pattern` (outermost first; nil matches any name).
    func isUnder(_ pattern: [String?]) -> Bool {
        var names: [String] = []
        var next = parent
        while let node = next, names.count < pattern.count {
            if node.parent == nil {
                names += node.name.split(separator: "/").reversed().prefix(pattern.count - names.count).map(String.init)
                break
            }
            names.append(node.name)
            next = node.parent
        }
        guard names.count == pattern.count else { return false }
        return zip(pattern, names.reversed()).allSatisfy { $0 == nil || $0 == $1 }
    }

    func hasSibling(_ name: String) -> Bool {
        parent?.child(named: name)?.kind == .file
    }
}
