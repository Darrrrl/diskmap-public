import Foundation

public enum GitState: Equatable, Sendable {
    case absent, unknown
    case checked(dirty: Bool, localCommits: Bool)

    public var description: String {
        switch self {
        case .absent: "No Git repository at project root"
        case .unknown: "Git status unavailable — check manually"
        case .checked(true, true): "Uncommitted changes and possibly unpushed commits"
        case .checked(true, false): "Uncommitted changes"
        case .checked(false, true): "Possibly unpushed commits"
        case .checked(false, false): "Clean · no local-only commits found"
        }
    }
}

public struct OldProject: Sendable, Identifiable {
    public let node: Node
    public let git: GitState
    public var id: ObjectIdentifier { node.id }

    private static let manifests: Set<String> = [
        "Package.swift", "package.json", "Cargo.toml", "go.mod", "pyproject.toml",
        "pom.xml", "build.gradle", "build.gradle.kts", "CMakeLists.txt", "Gemfile"
    ]
    private static let ignored: Set<String> = [
        ".git", ".Trash", "node_modules", ".build", "target", "DerivedData", ".venv", "Pods", "vendor",
        "site-packages", "dist-packages"
    ]

    public static func find(in root: Node, now: Date = .now) -> [OldProject] {
        let cutoff = Int64(now.timeIntervalSince1970) - 90 * 86400
        var results = [OldProject]()
        var stack = [root]
        while let folder = stack.popLast(), !Task.isCancelled {
            let name = (folder.name as NSString).lastPathComponent
            guard Scanner.shouldEnter(folder), !ignored.contains(name), !name.lowercased().hasSuffix(".app") else { continue }
            // Tool-managed folders below the scan root; the root itself is always searched.
            if folder !== root, name.hasPrefix(".") || (name == "mod" && folder.parentName == "pkg") { continue }
            let git = folder.child(named: ".git")
            let project = git != nil || folder.children.contains {
                ($0.kind == .file && manifests.contains($0.name)) ||
                ($0.kind == .directory && $0.name.hasSuffix(".xcodeproj"))
            }
            if project {
                if folder.lastModified <= cutoff {
                    results.append(OldProject(node: folder, git: git.map { Git.inspect(folder, metadata: $0) } ?? .absent))
                }
                // A workspace is one project, even when it contains multiple manifests.
                continue
            }
            // Of ~/Library only iCloud Drive and CloudStorage (Dropbox, OneDrive, Google Drive, Box) hold the user's own projects.
            let inLibrary = name == "Library" && folder.isUnder(["Users", nil])
            stack += folder.children.filter { $0.kind == .directory && (!inLibrary || ["Mobile Documents", "CloudStorage"].contains($0.name)) }
        }
        return results.sorted { $0.node.size > $1.node.size }
    }
}

enum Git {
    // Limit output retained even for a repository with millions of untracked files.
    static func run(_ path: String, _ arguments: [String], limit: Int = 65536) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false",
                             "-c", "core.hooksPath=/dev/null", "-C", path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
                               "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0",
                               "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": ""]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
            var output = Data()
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
                output.append(chunk.prefix(limit - output.count))
            }
            process.waitUntilExit()
            return process.terminationStatus == 0 ? output : nil
        } catch { return nil }
    }

    static func inspect(_ folder: Node, metadata: Node) -> GitState {
        guard metadata.kind == .directory, !JunkItem.incomplete(folder),
              metadata.child(named: "config")?.kind == .file,
              metadata.child(named: "commondir") == nil,
              metadata.child(named: "config.worktree") == nil else { return .unknown }
        // Avoid commands configured by the repository (including external clean filters).
        let path = folder.path
        guard let config = run(path, ["config", "--file", ".git/config", "--no-includes", "--name-only", "--list"]),
              config.count < 65536, let keys = String(data: config, encoding: .utf8)?.lowercased(),
              !keys.split(separator: "\n").contains(where: { key in
                  ["filter.", "include.", "includeif.", "core.worktree", "extensions.", "core.alternaterefscommand"].contains { key.hasPrefix($0) }
              }),
              let status = run(path, ["status", "--porcelain=v1", "--ignore-submodules=all", "--untracked-files=normal"], limit: 1),
              let local = run(path, ["rev-list", "--max-count=1", "--branches", "--not", "--remotes"], limit: 1)
        else { return .unknown }
        if !local.isEmpty { return .checked(dirty: !status.isEmpty, localCommits: true) }
        if let head = run(path, ["rev-list", "--max-count=1", "HEAD", "--not", "--remotes"], limit: 1) {
            return .checked(dirty: !status.isEmpty, localCommits: !head.isEmpty)
        }
        // A newly initialized repository may have no commits yet.
        guard run(path, ["symbolic-ref", "-q", "HEAD"]) != nil else { return .unknown }
        return .checked(dirty: !status.isEmpty, localCommits: false)
    }
}
