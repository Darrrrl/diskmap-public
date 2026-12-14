import Darwin
import Foundation
import Synchronization

/// Live counts while a scan runs, and a way to stop it. Safe to read from any thread.
public final class ScanProgress: Sendable {
    private let files = Atomic<Int>(0)
    private let bytes = Atomic<Int64>(0)
    private let cancelled = Atomic<Bool>(false)

    public init() {}

    public var fileCount: Int { files.load(ordering: .relaxed) }
    /// Before hard links and clones are counted once, so slightly high.
    public var bytesFound: Int64 { bytes.load(ordering: .relaxed) }
    public var isCancelled: Bool { cancelled.load(ordering: .relaxed) }
    /// The scan stops soon after and throws CancellationError.
    public func cancel() { cancelled.store(true, ordering: .relaxed) }

    func add(files count: Int, bytes size: Int64) {
        files.wrappingAdd(count, ordering: .relaxed)
        bytes.wrappingAdd(size, ordering: .relaxed)
    }
}

public struct ScanError: Sendable, Equatable {
    public let path: String
    /// errno value, e.g. EACCES or EPERM (Full Disk Access missing).
    public let code: Int32
}

extension ScanError {
    public var cause: String {
        switch code {
        case EPERM: "Blocked by macOS privacy protection (Full Disk Access)"
        case EACCES: "No permission to read"
        case ENAMETOOLONG: "Path longer than 1024 bytes"
        case ENOENT: "Removed during the scan"
        default: String(cString: strerror(code))
        }
    }

    /// Largest group first, then A-Z by cause. Paths keep their input order.
    public static func byCause(_ errors: [ScanError]) -> [(cause: String, paths: [String])] {
        Dictionary(grouping: errors, by: \.cause)
            .map { (cause: $0.key, paths: $0.value.map(\.path)) }
            .sorted { $0.paths.count != $1.paths.count ? $0.paths.count > $1.paths.count : $0.cause < $1.cause }
    }
}

public struct ScanResult: Sendable {
    public let root: Node
    public let errors: [ScanError]
    /// Everything that is not a folder.
    public let fileCount: Int
}

public enum Scanner {
    public static let defaultThreads = min(ProcessInfo.processInfo.activeProcessorCount, 8)

    /// Reads the tree at `path` without following symlinks or entering other volumes and iCloud-only folders.
    /// The root itself may be a symlink the user picked; it is resolved.
    public static func scan(path: String, threads: Int = defaultThreads, progress: ScanProgress = ScanProgress()) throws -> ScanResult {
        let rootPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var st = stat()
        guard lstat(rootPath, &st) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        guard st.st_mode & S_IFMT == S_IFDIR else {
            let root = Node(name: rootPath, parent: nil, kind: st.st_mode & S_IFMT == S_IFREG ? .file : .other,
                            flags: classify(fileFlags: st.st_flags, mountStatus: 0),
                            size: Int64(st.st_blocks) * 512, logicalSize: Int64(st.st_size),
                            lastModified: Int64(st.st_mtimespec.tv_sec))
            return ScanResult(root: root, errors: [], fileCount: 1)
        }

        let root = Node(name: rootPath, parent: nil, kind: .directory, lastModified: Int64(st.st_mtimespec.tv_sec))
        let queue = WorkQueue(root, progress: progress)
        let results = Results()
        DispatchQueue.concurrentPerform(iterations: max(threads, 1)) { _ in
            // Never download iCloud files or folders just because we looked at them.
            setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
            var reader = DirectoryReader()
            while let dir = queue.pop() {
                queue.finish(pushing: reader.read(dir, progress: progress))
            }
            results.add(reader)
        }
        if progress.isCancelled { throw CancellationError() }
        countShared(results.shared)
        total(root)
        return ScanResult(root: root, errors: results.errors.sorted { $0.path < $1.path }, fileCount: results.fileCount)
    }

    /// Flags that come from the file system entry alone.
    static func classify(fileFlags: UInt32, mountStatus: UInt32) -> NodeFlags {
        var flags: NodeFlags = []
        if fileFlags & UInt32(SF_DATALESS) != 0 { flags.insert(.cloudOnly) }
        if mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER) != 0 { flags.insert(.otherVolume) }
        return flags
    }

    static func shouldEnter(_ node: Node) -> Bool {
        node.kind == .directory && node.flags.isDisjoint(with: [.cloudOnly, .otherVolume, .unreadable])
    }

    /// Hard links and APFS clones: count shared space once, under the first path (sorted), so results do not depend on thread timing.
    // shortcut: an edited clone gets a new clone ID, so it is counted in full like Finder does (overcounting its still-shared blocks); exact needs block-level comparison, worth it only if users report inflated totals.
    static func countShared(_ shared: [Shared]) {
        struct Key: Hashable { let device: Int32, id: UInt64 }
        var inodes = shared.filter { !$0.hardLinked }
        for group in Dictionary(grouping: shared.filter(\.hardLinked), by: { Key(device: $0.device, id: $0.fileID) }).values {
            let sorted = group.sorted { $0.node.path < $1.node.path }
            for entry in sorted { entry.node.flags.insert(.hardLink) }
            for entry in sorted.dropFirst() {
                entry.node.size = 0
                entry.node.logicalSize = 0
            }
            inodes.append(sorted[0])
        }
        for group in Dictionary(grouping: inodes.filter(\.cloned), by: { Key(device: $0.device, id: $0.cloneID) }).values {
            let sorted = group.sorted { $0.node.path < $1.node.path }
            for entry in sorted { entry.node.flags.insert(.clone) }
            // The others pay only for the blocks they no longer share.
            for entry in sorted.dropFirst() { entry.node.size = entry.privateSize }
        }
    }

    /// Adds up folders bottom-up and sorts children largest first.
    static func total(_ node: Node) {
        guard node.kind == .directory else { return }
        var size: Int64 = 0, logical: Int64 = 0, newest = node.lastModified
        for child in node.children {
            total(child)
            size += child.size
            logical += child.logicalSize
            newest = max(newest, child.lastModified)
        }
        node.size = size
        node.logicalSize = logical
        node.lastModified = newest
        node.children.sort { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
    }
}

/// A file that may share its space with another entry.
struct Shared {
    let node: Node
    let device: Int32
    let fileID: UInt64
    let cloneID: UInt64
    let privateSize: Int64
    let hardLinked: Bool
    let cloned: Bool
}

/// Folders waiting to be read. Ends when nothing is queued and no worker is still reading, or on cancel.
private final class WorkQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private let progress: ScanProgress
    private var stack: [Node]
    private var pending = 1

    init(_ root: Node, progress: ScanProgress) {
        stack = [root]
        self.progress = progress
    }

    func pop() -> Node? {
        condition.lock()
        defer { condition.unlock() }
        while stack.isEmpty || progress.isCancelled {
            if pending == 0 || progress.isCancelled { return nil }
            condition.wait()
        }
        return stack.removeLast()
    }

    func finish(pushing folders: [Node]) {
        condition.lock()
        stack.append(contentsOf: folders)
        pending += folders.count - 1
        condition.broadcast()
        condition.unlock()
    }
}

private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var errors: [ScanError] = []
    private(set) var shared: [Shared] = []
    private(set) var fileCount = 0

    func add(_ reader: DirectoryReader) {
        lock.withLock {
            errors += reader.errors
            shared += reader.shared
            fileCount += reader.fileCount
        }
    }
}

/// Reads one folder at a time with getattrlistbulk: one system call returns many entries with all their attributes.
private struct DirectoryReader {
    var errors: [ScanError] = []
    var shared: [Shared] = []
    var fileCount = 0
    private var buffer = [UInt8](repeating: 0, count: 256 * 1024)
    private var request: attrlist = {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_DEVID)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FLAGS)
            | attrgroup_t(ATTR_CMN_FILEID) | attrgroup_t(ATTR_CMN_ERROR)
        list.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        list.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_TOTALSIZE) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) | attrgroup_t(ATTR_CMNEXT_CLONEID) | attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
        return list
    }()

    /// Fills in `dir.children` and returns the subfolders to read next.
    mutating func read(_ dir: Node, progress: ScanProgress) -> [Node] {
        let path = dir.path
        // shortcut: full paths fail past PATH_MAX (1024 bytes) and are reported as errors; switch to openat from the parent if that shows up in practice.
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            fail(dir, path: path, code: errno)
            return []
        }
        defer { close(fd) }

        var children: [Node] = []
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                getattrlistbulk(fd, &request, raw.baseAddress, raw.count, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            }
            if count < 0 {
                fail(dir, path: path, code: errno) // keep what was read so far
                break
            }
            if count == 0 { break }
            buffer.withUnsafeBytes { raw in
                var entry = raw.baseAddress!
                for _ in 0..<count {
                    children.append(parse(entry, parent: dir))
                    entry += Int(entry.loadUnaligned(as: UInt32.self))
                }
            }
        }
        dir.children = children
        let files = children.filter { $0.kind != .directory }
        progress.add(files: files.count, bytes: files.reduce(0) { $0 + $1.size })
        return children.filter(Scanner.shouldEnter)
    }

    private mutating func fail(_ node: Node, path: String, code: Int32) {
        node.flags.insert(.unreadable)
        errors.append(ScanError(path: path, code: code))
    }

    /// Attributes are packed in the order of their bits, each only if present in the returned set.
    private mutating func parse(_ entry: UnsafeRawPointer, parent: Node) -> Node {
        var p = entry + 4
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size
        func has(_ group: attrgroup_t, _ bit: Int32) -> Bool { group & attrgroup_t(bit) != 0 }
        func next<T>(_ type: T.Type) -> T {
            defer { p += MemoryLayout<T>.size }
            return p.loadUnaligned(as: T.self)
        }

        var name = "", device: Int32 = 0, type: UInt32 = 0, modified: Int64 = 0, fileFlags: UInt32 = 0
        var fileID: UInt64 = 0, error: UInt32 = 0, mountStatus: UInt32 = 0, links: UInt32 = 1
        var length: Int64 = 0, allocated: Int64 = 0, privateSize: Int64 = 0, cloneID: UInt64 = 0, extFlags: UInt64 = 0

        let common = returned.commonattr
        if has(common, ATTR_CMN_NAME) {
            let ref = p.loadUnaligned(as: attrreference_t.self)
            let bytes = UnsafeRawBufferPointer(start: p + Int(ref.attr_dataoffset), count: max(Int(ref.attr_length) - 1, 0))
            name = String(decoding: bytes, as: UTF8.self)
            p += MemoryLayout<attrreference_t>.size
        }
        if has(common, ATTR_CMN_DEVID) { device = next(Int32.self) }
        if has(common, ATTR_CMN_OBJTYPE) { type = next(UInt32.self) }
        if has(common, ATTR_CMN_MODTIME) { modified = Int64(next(timespec.self).tv_sec) }
        if has(common, ATTR_CMN_FLAGS) { fileFlags = next(UInt32.self) }
        if has(common, ATTR_CMN_FILEID) { fileID = next(UInt64.self) }
        if has(common, ATTR_CMN_ERROR) { error = next(UInt32.self) }
        if has(returned.dirattr, ATTR_DIR_MOUNTSTATUS) { mountStatus = next(UInt32.self) }
        if has(returned.fileattr, ATTR_FILE_LINKCOUNT) { links = next(UInt32.self) }
        if has(returned.fileattr, ATTR_FILE_TOTALSIZE) { length = next(Int64.self) }
        if has(returned.fileattr, ATTR_FILE_ALLOCSIZE) { allocated = next(Int64.self) }
        if has(returned.forkattr, ATTR_CMNEXT_PRIVATESIZE) { privateSize = next(Int64.self) }
        if has(returned.forkattr, ATTR_CMNEXT_CLONEID) { cloneID = next(UInt64.self) }
        if has(returned.forkattr, ATTR_CMNEXT_EXT_FLAGS) { extFlags = next(UInt64.self) }

        let kind: Kind = switch type {
        case VREG.rawValue: .file
        case VDIR.rawValue: .directory
        case VLNK.rawValue: .symlink
        default: .other
        }
        let node = Node(name: name, parent: parent, kind: kind,
                        flags: Scanner.classify(fileFlags: fileFlags, mountStatus: mountStatus),
                        size: allocated, logicalSize: length, lastModified: modified)
        node.fileID = fileID
        node.device = device
        if error != 0 { fail(node, path: node.path, code: Int32(error)) }
        if kind != .directory { fileCount += 1 }
        let cloned = extFlags & UInt64(EF_MAY_SHARE_BLOCKS) != 0
        if kind == .file, links > 1 || cloned {
            shared.append(Shared(node: node, device: device, fileID: fileID, cloneID: cloneID,
                                 privateSize: privateSize, hardLinked: links > 1, cloned: cloned))
        }
        return node
    }
}
